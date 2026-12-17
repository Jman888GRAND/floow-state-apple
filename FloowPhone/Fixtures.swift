#if DEBUG
import AVFoundation
import FloowKit
import Foundation
import ImageIO
import SwiftUI
import UIKit

/// A stand-in for the API, for the unit tests and the UI tests (which launch the app with FLOOW_FIXTURES set to a
/// scenario). Its answers are synthetic, in the shapes of Schema/api-schema.json. It records every request, and
/// signing out a device or saving a class changes its later answers.
final class FixtureAPI: URLProtocol {
    enum Scenario: String, Sendable {
        /// A member with paid time left
        case member
        /// The App Review demo account: reads only, every change refused with 403 demo_account
        case demo
        /// A member whose membership has ended
        case lapsed
        /// An account with no membership: every play refused unless the class is granted to it (the player's grant
        /// path; the class page does not offer Play to it yet)
        case visitor
        /// An account with no membership, signed in with Apple and with no email address on it
        case appleOnly
    }

    /// Why a sign-in code is refused with 429 too_many_tries, as the API does on iOS
    enum CodeLimit: Sendable {
        /// The code had too many wrong tries: a new code works
        case spent
        /// The address's hourly limit: every code is refused, a new one too, until the hour has passed
        case locked
    }

    struct Request: Sendable {
        let method: String
        let path: String
        let client: String?
        let authorization: String?
        let body: Data?
    }

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var scenario = Scenario.member
        var requests: [Request] = []
        var signedOutDevices: Set<String> = []
        var saved: Set<String> = []
        var offline: Set<String> = []
        var slow: Set<String> = []
        var askStepUp = false
        var steppedUp = false
        var nonceLifeMs = 600_000
        var held: [String: DispatchSemaphore] = [:]
        var granted: Set<String> = []
        var revoked: Set<String> = []
        var noncesIssued = 0
        var appleConfigured = true
        var appleOutage = false
        var appleRateLimited = false
        var email = "member@example.com"
        var codeLimit: CodeLimit?
        var codeRequestsLimited = false
        var oldShape = false
        var todayTitle: String?
    }

    private static let state = State()

    static let appleNonce = "nonce-5c1e9a0f7d2b"
    private static let paidThrough = 1_799_928_000_000  // 14 January 2027, Melbourne

    static func reset(_ scenario: Scenario) {
        state.lock.withLock {
            state.scenario = scenario
            state.requests = []
            state.signedOutDevices = []
            state.saved = ["c-bi-2"]
            state.offline = []
            state.slow = []
            state.askStepUp = false
            state.steppedUp = false
            state.nonceLifeMs = 600_000
            state.held.values.forEach { $0.signal() }
            state.held = [:]
            state.granted = []
            state.revoked = []
            state.noncesIssued = 0
            state.appleConfigured = true
            state.appleOutage = false
            state.appleRateLimited = false
            state.email = "member@example.com"
            state.codeLimit = nil
            state.codeRequestsLimited = false
            state.oldShape = false
            // A UI test's longer name for today's class, Morning flow
            state.todayTitle = ProcessInfo.processInfo.environment["FLOOW_TODAY_TITLE"]
        }
    }

    /// Answers as the API did before class pictures and the finished flag: no thumb_url, and progress without finished.
    static func oldShape() {
        state.lock.withLock { state.oldShape = true }
    }

    /// The class plays for an account without access, as a per-account class grant will allow.
    static func grant(_ classId: String) {
        state.lock.withLock { _ = state.granted.insert(classId) }
    }

    /// Calls to `path` are refused with 401 session_revoked.
    static func revoke(_ path: String) {
        state.lock.withLock { _ = state.revoked.insert(path) }
    }

    /// Calls to `path` get no answer until `release(path)`.
    static func hold(_ path: String) {
        state.lock.withLock { state.held[path] = DispatchSemaphore(value: 0) }
    }

    static func release(_ path: String) {
        state.lock.withLock { state.held.removeValue(forKey: path) }?.signal()
    }

    /// Calls to `path` fail as if the phone had no connection.
    static func offline(_ path: String) {
        state.lock.withLock { _ = state.offline.insert(path) }
    }

    /// Calls to `path` are answered again.
    static func online(_ path: String) {
        state.lock.withLock { _ = state.offline.remove(path) }
    }

    /// Long enough for a slow simulator, whose screen reads can take several seconds each, to see the page loading
    static let slowAnswer: TimeInterval = 12

    /// Calls to `path` are answered `slowAnswer` seconds late, so a UI test sees the page loading.
    static func slow(_ path: String) {
        state.lock.withLock { _ = state.slow.insert(path) }
    }

    /// The nonce route answers 503 maintenance until called again with false.
    static func appleOutage(_ on: Bool) {
        state.lock.withLock { state.appleOutage = on }
    }

    /// The nonce route answers 429 rate_limited until called again with false.
    static func appleRateLimited(_ on: Bool) {
        state.lock.withLock { state.appleRateLimited = on }
    }

    /// The member account's email address.
    static func email(_ address: String) {
        state.lock.withLock { state.email = address }
    }

    /// Sign-in codes are refused with 429 too_many_tries.
    static func codeLimit(_ limit: CodeLimit) {
        state.lock.withLock { state.codeLimit = limit }
    }

    /// Code requests answer 429 rate_limited until called again with false.
    static func codeRequestsLimited(_ on: Bool) {
        state.lock.withLock { state.codeRequestsLimited = on }
    }

    /// Sign in with Apple answers 503 not_configured, as the API does before it has Apple's keys.
    static func appleNotConfigured() {
        state.lock.withLock { state.appleConfigured = false }
    }

    /// The next device sign-out wants a fresh step-up first.
    static func askForStepUp() {
        state.lock.withLock { state.askStepUp = true }
    }

    /// How long each Apple nonce lasts from when it is issued.
    static func nonceLife(ms: Int) {
        state.lock.withLock { state.nonceLifeMs = ms }
    }

    static var requests: [Request] {
        state.lock.withLock { state.requests }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let method = request.httpMethod ?? "GET"
        let path = request.url?.path ?? ""
        let recorded = Request(method: method, path: path, client: request.value(forHTTPHeaderField: "X-Floow-Client"),
                               authorization: request.value(forHTTPHeaderField: "Authorization"), body: Self.body(of: request))
        let gate = Self.state.lock.withLock {
            Self.state.requests.append(recorded)
            return Self.state.held[path]
        }
        gate?.wait()
        let (answer, slow): ((Int, String)?, Bool) = Self.state.lock.withLock {
            (Self.state.offline.contains(path) ? nil : Self.reply(recorded, Self.state), Self.state.slow.contains(path))
        }
        guard let answer else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        late = answer
        if slow {
            // On this thread's run loop, where URL loading expects the answer
            perform(#selector(answerLate), with: nil, afterDelay: Self.slowAnswer)
        } else {
            answerLate()
        }
    }

    private var late: (Int, String)?

    @objc private func answerLate() {
        guard let late else { return }
        let (status, json) = late
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    // URLSession hands a protocol the body as a stream rather than as httpBody.
    private static func body(of request: URLRequest) -> Data? {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }

    private static let refused = (403, #"{"error":"demo_account"}"#)

    private static func reply(_ request: Request, _ s: State) -> (Int, String) {
        let demo = s.scenario == .demo
        let path = request.path
        if s.revoked.contains(path) { return (401, #"{"error":"session_revoked"}"#) }
        switch (request.method, path) {
        case ("POST", "/api/auth/code/request"):
            if s.codeRequestsLimited { return (429, #"{"error":"rate_limited"}"#) }
            // A new code replaces a spent one; the hourly limit stays
            if s.codeLimit == .spent { s.codeLimit = nil }
            return (200, #"{"sent":true}"#)
        case ("POST", "/api/auth/code/verify"):
            let code = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["code"] as? String
            if s.codeLimit != nil { return (429, #"{"error":"too_many_tries"}"#) }
            if code == "000000" { return (400, #"{"error":"code_invalid"}"#) }
            return (200, #"{"token":"tok-\#(s.scenario.rawValue)","member":\#(me(s.scenario, email: s.email))}"#)
        case ("POST", "/api/auth/apple/nonce"):
            if !s.appleConfigured { return (503, #"{"error":"not_configured"}"#) }
            if s.appleOutage { return (503, #"{"error":"maintenance"}"#) }
            if s.appleRateLimited { return (429, #"{"error":"rate_limited"}"#) }
            // A new nonce each time: the first is `appleNonce`
            s.noncesIssued += 1
            let nonce = s.noncesIssued == 1 ? appleNonce : "\(appleNonce)-\(s.noncesIssued)"
            return (200, #"{"nonce":"\#(nonce)","expires_at":\#(Int(Date().timeIntervalSince1970 * 1000) + s.nonceLifeMs)}"#)
        case ("POST", "/api/auth/apple/native"):
            return (200, #"{"token":"tok-apple","member":\#(me(s.scenario, email: s.email)),"created":false}"#)
        case ("POST", "/api/auth/sign-out"):
            return (200, #"{"signed_out":true}"#)
        case ("POST", "/api/auth/step-up/request"):
            return (200, #"{"sent":true}"#)
        case ("POST", "/api/auth/step-up/verify"):
            let code = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["code"] as? String
            if s.codeLimit != nil { return (429, #"{"error":"too_many_tries"}"#) }
            if code == "000000" { return (400, #"{"error":"code_invalid"}"#) }
            s.steppedUp = true
            return (200, #"{"step_up_until":1797000600000}"#)
        case ("GET", "/api/me"):
            return (200, me(s.scenario, email: s.email))
        case ("GET", "/api/today"):
            return (200, #"{"class":\#(summary(classes[0], s))}"#)
        case ("GET", "/api/classes"):
            return (200, #"{"classes":[\#(classes.map { summary($0, s) }.joined(separator: ","))]}"#)
        case ("GET", _) where path.hasPrefix("/api/classes/"):
            guard let item = classes.first(where: { "/api/classes/\($0.id)" == path }) else {
                return (404, #"{"error":"class_unknown"}"#)
            }
            return (200, detail(item, s))
        case ("GET", "/api/practice"):
            let saved = s.saved.sorted().map { "\"\($0)\"" }.joined(separator: ",")
            let left = progress.sorted { $0.key < $1.key }.map { id, place in
                let finished = s.oldShape ? "" : #","finished":\#(place.finished)"#
                return #"{"class_id":"\#(id)","position_ms":\#(place.ms)\#(finished)}"#
            }
            // Morning flow twice, the newer play left part way
            let history = #"[{"play_id":"p-3","class_id":"c-bi-1","started_at":1797600000000,"played_ms":754000,"completed":false},{"play_id":"p-1","class_id":"c-strength-1","started_at":1797500000000,"played_ms":1500000,"completed":true},{"play_id":"p-2","class_id":"c-bi-1","started_at":1797400000000,"played_ms":300000,"completed":false}]"#
            return (200, #"{"history":\#(history),"saved":[\#(saved)],"progress":[\#(left.joined(separator: ","))]}"#)
        case ("PUT", _) where path.hasPrefix("/api/saved/"):
            if demo { return refused }
            s.saved.insert(String(path.dropFirst("/api/saved/".count)))
            return (200, #"{"saved":true}"#)
        case ("DELETE", _) where path.hasPrefix("/api/saved/"):
            if demo { return refused }
            s.saved.remove(String(path.dropFirst("/api/saved/".count)))
            return (200, #"{"saved":false}"#)
        case ("GET", "/api/account/devices"):
            let list = devices.filter { !s.signedOutDevices.contains($0.id) }.map(\.json).joined(separator: ",")
            return (200, #"{"devices":[\#(list)]}"#)
        case ("DELETE", _) where path.hasPrefix("/api/account/devices/"):
            if demo { return refused }
            if s.askStepUp && !s.steppedUp { return (403, #"{"error":"step_up_required"}"#) }
            s.signedOutDevices.insert(String(path.dropFirst("/api/account/devices/".count)))
            return (200, #"{"signed_out":true}"#)
        case ("POST", "/api/account/delete"):
            if demo { return refused }
            let confirm = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["confirm"] as? Bool
            if confirm == true { return (202, #"{"status":"deleting"}"#) }
            return (200, s.scenario == .member
                ? #"{"cancel_instead":{"until":\#(paidThrough),"line":"Cancel instead and keep watching until 14 January"}}"#
                : #"{"cancel_instead":null}"#)
        case ("POST", "/api/messages"):
            if demo { return refused }
            let classId = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["class_id"] as? String
            if let classId, !classes.contains(where: { $0.id == classId }) { return (404, #"{"error":"class_unknown"}"#) }
            return (201, #"{"id":"msg-\#(s.requests.count)"}"#)
        case ("GET", _) where path.hasPrefix("/api/progress/"):
            guard let place = progress[String(path.dropFirst("/api/progress/".count))] else {
                return (200, #"{"position_ms":null,"finished":false}"#)
            }
            return (200, #"{"position_ms":\#(place.ms),"finished":\#(place.finished)}"#)
        case ("POST", _) where path.hasPrefix("/api/play/"):
            let id = String(path.dropFirst("/api/play/".count))
            if [.lapsed, .visitor, .appleOnly].contains(s.scenario) && !s.granted.contains(id) { return (403, #"{"error":"no_access"}"#) }
            guard classes.contains(where: { $0.id == id }) else { return (404, #"{"error":"class_unknown"}"#) }
            let expires = Int(Date().timeIntervalSince1970 * 1000) + 3_600_000
            return (200, #"{"play_id":"play.\#(id)","playback_id":"pb.\#(id)","playback_token":"pt.\#(id)","report_credential":"rc.\#(id)","expires_at":\#(expires)}"#)
        case ("POST", _) where path.hasPrefix("/api/plays/") && path.hasSuffix("/report"):
            return (200, #"{"accepted":true}"#)
        case ("POST", "/api/events"):
            return (202, "{}")
        default:
            return (404, #"{"error":"not_found"}"#)
        }
    }

    private static func me(_ scenario: Scenario, email: String) -> String {
        switch scenario {
        case .member:
            return #"{"id":"m-member","email":"\#(email)","email_verified":true,"apple_linked":false,"status":"active","is_demo":false,"access":true,"subscription":{"status":"active","plan":"yearly","currency":"AUD","amount":38000,"paid_through":\#(paidThrough),"trial_ends_at":null,"grace_until":null,"pause_starts_at":null,"pause_resumes_at":null,"pending_plan":null,"pending_plan_from":null,"lines":["A$380 a year, renews on 14 January."]}}"#
        case .demo:
            return #"{"id":"m-demo","email":"demo@example.com","email_verified":true,"apple_linked":false,"status":"active","is_demo":true,"access":true,"subscription":{"status":"comp","plan":null,"currency":null,"amount":null,"paid_through":null,"trial_ends_at":null,"grace_until":null,"pause_starts_at":null,"pause_resumes_at":null,"pending_plan":null,"pending_plan_from":null,"lines":["Complimentary membership."]}}"#
        case .visitor:
            return #"{"id":"m-visitor","email":"visitor@example.com","email_verified":true,"apple_linked":false,"status":"active","is_demo":false,"access":false,"subscription":null}"#
        case .appleOnly:
            return #"{"id":"m-apple","email":null,"email_verified":false,"apple_linked":true,"status":"active","is_demo":false,"access":false,"subscription":null}"#
        case .lapsed:
            return #"{"id":"m-lapsed","email":"lapsed@example.com","email_verified":true,"apple_linked":false,"status":"active","is_demo":false,"access":false,"subscription":{"status":"ended","plan":"monthly","currency":"AUD","amount":3800,"paid_through":1790000000000,"trial_ends_at":null,"grace_until":null,"pause_starts_at":null,"pause_resumes_at":null,"pending_plan":null,"pending_plan_from":null,"lines":["Your membership has ended.","Your class history is kept if you come back."]}}"#
        }
    }

    struct Item: Sendable {
        let id: String
        let title: String
        let type: String
        let area: String?
        let seconds: Int?
        let kit: String?
        let published: Int
    }

    static let classes = [
        Item(id: "c-bi-1", title: "Morning flow", type: "body_intelligence", area: "Spine", seconds: 1800, kit: nil, published: 1_797_000_000_000),
        Item(id: "c-bi-2", title: "Hips and walking", type: "body_intelligence", area: "Lower body", seconds: 2400, kit: "Mat", published: 1_796_000_000_000),
        Item(id: "c-strength-1", title: "Long strength", type: "strength", area: "Full body", seconds: 2700, kit: "Light weights", published: 1_795_000_000_000),
        Item(id: "c-strength-2", title: "Upper body hold", type: "strength", area: "Upper body", seconds: 1200, kit: "Heavier weights", published: 1_794_000_000_000),
        Item(id: "c-breath-1", title: "Arrive", type: "breathwork", area: nil, seconds: 420, kit: nil, published: 1_793_000_000_000),
        Item(id: "c-sound-1", title: "Bowl rest", type: "sound", area: nil, seconds: 600, kit: nil, published: 1_792_000_000_000),
    ]

    /// Morning flow was left part way; Long strength was played to its end.
    private static let progress: [String: (ms: Int, finished: Bool)] = [
        "c-bi-1": (754_000, false),
        "c-strength-1": (2_700_000, true),
    ]

    /// The classes as the app decodes them.
    static var classList: [ClassSummary] {
        let json = #"{"classes":[\#(classes.map { summary($0) }.joined(separator: ","))]}"#
        return (try? JSONDecoder().decode(ClassesResponse.self, from: Data(json.utf8)).classes) ?? []
    }

    /// Each class type's still: dark, so the UI tests can tell it from the light grey block, at least at its left edge
    private static let stillColours: [String: UInt32] = ["body_intelligence": 0x4F6B5D, "strength": 0x6B4F3F, "breathwork": 0x3F556B]

    /// Plain stills drawn here into the app's temporary folder, so no picture comes from the network: one per class
    /// type, with no people and no brand. Sound has none drawn, so its picture fails to load.
    private static let stills: URL = {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("floow-stills", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (type, hex) in stillColours {
            guard let context = CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            context.setFillColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                                 blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
            context.setFillColor(gray: 1, alpha: 0.2)
            context.fillEllipse(in: CGRect(x: 300, y: 80, width: 200, height: 200))
            let url = folder.appendingPathComponent("\(type).png")
            guard let image = context.makeImage(),
                  let file = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(file, image, nil)
            CGImageDestinationFinalize(file)
        }
        return folder
    }()

    /// The picture the stand-in API gives a class
    static func thumb(_ id: String) -> URL? {
        classes.first { $0.id == id }.map { stills.appendingPathComponent("\($0.type).png") }
    }

    private static func quoted(_ value: String?) -> String {
        value.map { "\"\($0)\"" } ?? "null"
    }

    private static func fields(_ c: Item, _ s: State?) -> String {
        let picture = s?.oldShape == true ? "" : thumb(c.id).map { #","thumb_url":"\#($0.absoluteString)""# } ?? ""
        let title = c.id == classes[0].id ? s?.todayTitle ?? c.title : c.title
        return #""id":"\#(c.id)","title":"\#(title)","type":"\#(c.type)","body_area":\#(quoted(c.area)),"duration_s":\#(c.seconds.map { String($0) } ?? "null"),"kit":\#(quoted(c.kit)),"published_at":\#(c.published)\#(picture)"#
    }

    private static func summary(_ c: Item, _ s: State? = nil) -> String {
        "{\(fields(c, s))}"
    }

    private static func detail(_ c: Item, _ s: State) -> String {
        #"{\#(fields(c, s)),"description":"Slow, steady work, at your own pace.","series_ids":[]}"#
    }

    private struct SignedInDevice: Sendable {
        let id: String
        let json: String
    }

    private static let devices = [
        SignedInDevice(id: "s-phone", json: #"{"id":"s-phone","client":"ios","label":null,"created_at":1796000000000,"last_seen_at":1797000000000,"current":true}"#),
        SignedInDevice(id: "s-web", json: #"{"id":"s-web","client":"web","label":null,"created_at":1795000000000,"last_seen_at":1796500000000,"current":false}"#),
        SignedInDevice(id: "s-tv", json: #"{"id":"s-tv","client":"tvos","label":"Living room","created_at":1795000000000,"last_seen_at":1796900000000,"current":false}"#),
    ]
}

extension Session {
    static func fixture(_ scenario: FixtureAPI.Scenario, token: String? = nil, cast: (any CastLink)? = nil,
                        airPlay: FixtureAirPlay? = nil) -> Session {
        FixtureAPI.reset(scenario)
        AirPlay.link = airPlay ?? FixtureAirPlay()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureAPI.self]
        let session = Session(tokens: MemoryTokenStore(token), urlSession: URLSession(configuration: config), cast: cast)
        session.stream = FixtureStream.item
        return session
    }
}

/// A stand-in Chromecast. It records what the player asks of it; the tests connect it and script its loads. With
/// `plays`, it is the UI tests' TV: the picker chooses "Living room" at once, and a loaded class plays 30 times as
/// fast to its end, unless paused. As Google's SDK does with this phone as the only sender, ending the session stops
/// the receiver.
@MainActor
final class FixtureCast: CastLink {
    struct Sent: Equatable {
        let control: CastControl
        let media: String
    }

    private(set) var device: String?
    private(set) var media: String?
    weak var owner: AnyObject?
    var onEvent: (@MainActor (CastEvent) -> Void)?
    private(set) var chosen = 0
    private(set) var discoveries = 0
    private(set) var loads: [CastLoad] = []
    private(set) var stops = 0
    private(set) var detaches = 0
    /// Every control the phone sent, whether or not the TV took it
    private(set) var sent: [Sent] = []
    private(set) var volume: Float? = 0.5
    /// What the TV plays: only a load, a stop, the session ending or another phone changes it
    private(set) var receiving: String?
    /// Where the class has got to on the TV. Tests move it without a status event, as a TV playing on sends none.
    var position: Int?
    var loadError: (any Error)?
    /// A load that fails leaves the TV playing nothing, so the class before it is gone too
    var loadClearsTv = false
    /// Runs as each load goes out: the UI tests' API can go offline while a class is on the TV
    var onLoad: (() -> Void)?
    /// Each load waits for `finishLoad()`
    var holdLoads = false
    private var pending: CheckedContinuation<Void, Never>?
    private let plays: Bool
    private var playing: Task<Void, Never>?
    private var paused = false
    private var at = 0

    init(plays: Bool = false) {
        self.plays = plays
    }

    func discover() {
        discoveries += 1
    }

    func choose() {
        chosen += 1
        if plays { connect("Living room") }
    }

    /// As Google's SDK does at launch: the session from before is joined again, with whatever the TV plays, and no
    /// event.
    func resume(_ name: String, playing contentID: String) {
        device = name
        receiving = contentID
    }

    func control(_ control: CastControl, of media: String) {
        sent.append(Sent(control: control, media: media))
        guard media == self.media else { return }
        switch control {
        case .play: paused = false
        case .pause: paused = true
        case .seek(let ms): at = ms
        case .volume(let level): volume = level
        }
    }

    /// Another phone loads something else on the TV, and the TV says so.
    func otherSenderTakesOver(_ contentID: String) {
        otherSenderLoads(contentID)
        send(.replaced)
    }

    func connect(_ name: String) {
        device = name
        onEvent?(.connected)
    }

    func send(_ event: CastEvent) {
        onEvent?(event)
    }

    /// Another phone loads something else on the TV, and this one has not heard yet.
    func otherSenderLoads(_ contentID: String) {
        playing?.cancel()
        media = contentID
        receiving = contentID
    }

    func load(_ request: CastLoad) async throws {
        loads.append(request)
        onLoad?()
        let mine = loads.count, before = media, detached = detaches
        media = nil
        // As in the SDK, a new load replaces one still waiting, which fails
        finishLoad()
        if holdLoads { await withCheckedContinuation { pending = $0 } }
        guard loads.count == mine else { throw CastFailed() }
        if let loadError {
            if loadClearsTv {
                playing?.cancel()
                receiving = nil
            }
            // As GoogleCast does, the class before stays ours while the TV still plays it
            if detaches == detached, before != nil, receiving == before { media = before }
            throw loadError
        }
        media = request.contentID
        receiving = request.contentID
        guard plays else { return }
        let endMs = (FixtureAPI.classes.first { "play.\($0.id)" == request.contentID }?.seconds ?? 0) * 1000
        at = request.startMs
        paused = false
        playing = Task { [weak self] in
            while (try? await Task.sleep(for: .seconds(1))) != nil {
                guard let self else { return }
                if paused { continue }
                at += 30_000
                send(at >= endMs ? .finished : .position(at))
                if at >= endMs { return }
            }
        }
    }

    func finishLoad() {
        pending?.resume()
        pending = nil
    }

    /// As in the Cast SDK, ending the session from the only phone connected stops the TV, so stopping is the one way
    /// this fake ends a session from the phone: `stops` counts every one.
    func stop() {
        stops += 1
        sessionEnded()
    }

    func detach() {
        detaches += 1
        playing?.cancel()
        media = nil
    }

    /// The session ends: stopped from here, or the TV switched off. As GoogleCast does, the last place on the TV goes
    /// out first.
    func sessionEnded() {
        playing?.cancel()
        if let position, position > 0 { onEvent?(.position(position)) }
        device = nil
        media = nil
        receiving = nil
        onEvent?(.disconnected)
    }
}

/// A stand-in for AirPlay. The tests say whether a TV can be chosen, where the phone's audio goes, and whether video
/// shows on the TV for the check clip and for the class; it records what each check saw. The UI tests' AirPlay has a
/// TV to choose.
@MainActor
final class FixtureAirPlay: AirPlayLink {
    var available = true
    var audioRoute = false
    var clipShows = true
    var classShows = true
    private(set) var preflights = 0
    /// Play requests made before the check clip was tried
    private(set) var playRequestsAtPreflight: Int?
    private(set) var mutedWhenChecked: Bool?
    private(set) var rateWhenChecked: Float?
    private(set) var categoryWhenChecked: AVAudioSession.Category?

    func detect(_ on: Bool) {}

    func preflight() async -> Bool {
        preflights += 1
        categoryWhenChecked = AVAudioSession.sharedInstance().category
        playRequestsAtPreflight = FixtureAPI.requests.filter { $0.method == "POST" && $0.path.hasPrefix("/api/play/") }.count
        return clipShows
    }

    func confirm(_ player: AVPlayer) async -> Bool {
        mutedWhenChecked = player.isMuted
        rateWhenChecked = player.rate
        return classShows
    }

    func showing(_ player: AVPlayer) -> Bool {
        classShows
    }
}

/// The keyboard's top edge as the system tells the app, predictive bar included, for the UI tests to measure against.
struct KeyboardProbe: View {
    @State private var top: CGFloat?

    var body: some View {
        Color.black.opacity(0.01)
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel("Keyboard top")
            .accessibilityIdentifier("keyboard-top")
            .accessibilityValue(top.map { "\(Double($0))" } ?? "")
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) {
                top = ($0.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)?.minY
            }
    }
}

/// A stream that never arrives, so the stand-in player waits as if on a slow network, and never fails.
@MainActor
enum FixtureStream {
    private final class Stalled: NSObject, AVAssetResourceLoaderDelegate, Sendable {
        func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                            shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
            true
        }
    }

    private static let stalled = Stalled()

    static func item(_ grant: PlayGrant) -> AVPlayerItem {
        let asset = AVURLAsset(url: URL(string: "floow-fixture://stream/\(grant.playbackId).m3u8")!)
        asset.resourceLoader.setDelegate(stalled, queue: .main)
        return AVPlayerItem(asset: asset)
    }
}
#endif
