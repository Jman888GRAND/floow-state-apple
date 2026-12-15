#if DEBUG
import FloowKit
import Foundation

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
        var askStepUp = false
        var steppedUp = false
        var nonceLifeMs = 600_000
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
            state.askStepUp = false
            state.steppedUp = false
            state.nonceLifeMs = 600_000
        }
    }

    /// Calls to `path` fail as if the phone had no connection.
    static func offline(_ path: String) {
        state.lock.withLock { _ = state.offline.insert(path) }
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
        let answer: (Int, String)? = Self.state.lock.withLock {
            Self.state.requests.append(recorded)
            return Self.state.offline.contains(path) ? nil : Self.reply(recorded, Self.state)
        }
        guard let answer else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let (status, json) = answer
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
        switch (request.method, path) {
        case ("POST", "/api/auth/code/request"):
            return (200, #"{"sent":true}"#)
        case ("POST", "/api/auth/code/verify"):
            return (200, #"{"token":"tok-\#(s.scenario.rawValue)","member":\#(me(s.scenario))}"#)
        case ("POST", "/api/auth/apple/nonce"):
            return (200, #"{"nonce":"\#(appleNonce)","expires_at":\#(Int(Date().timeIntervalSince1970 * 1000) + s.nonceLifeMs)}"#)
        case ("POST", "/api/auth/apple/native"):
            return (200, #"{"token":"tok-apple","member":\#(me(s.scenario)),"created":false}"#)
        case ("POST", "/api/auth/sign-out"):
            return (200, #"{"signed_out":true}"#)
        case ("POST", "/api/auth/step-up/request"):
            return (200, #"{"sent":true}"#)
        case ("POST", "/api/auth/step-up/verify"):
            s.steppedUp = true
            return (200, #"{"step_up_until":1797000600000}"#)
        case ("GET", "/api/me"):
            return (200, me(s.scenario))
        case ("GET", "/api/today"):
            return (200, #"{"class":\#(summary(classes[0]))}"#)
        case ("GET", "/api/classes"):
            return (200, #"{"classes":[\#(classes.map(summary).joined(separator: ","))]}"#)
        case ("GET", _) where path.hasPrefix("/api/classes/"):
            guard let item = classes.first(where: { "/api/classes/\($0.id)" == path }) else {
                return (404, #"{"error":"class_unknown"}"#)
            }
            return (200, detail(item))
        case ("GET", "/api/practice"):
            let saved = s.saved.sorted().map { "\"\($0)\"" }.joined(separator: ",")
            return (200, #"{"history":[{"play_id":"p-1","class_id":"c-strength-1","started_at":1797500000000,"played_ms":1500000,"completed":true}],"saved":[\#(saved)],"progress":[]}"#)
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
        default:
            return (404, #"{"error":"not_found"}"#)
        }
    }

    private static func me(_ scenario: Scenario) -> String {
        switch scenario {
        case .member:
            return #"{"id":"m-member","email":"member@example.com","email_verified":true,"apple_linked":false,"status":"active","is_demo":false,"access":true,"subscription":{"status":"active","plan":"yearly","currency":"AUD","amount":38000,"paid_through":\#(paidThrough),"trial_ends_at":null,"grace_until":null,"pause_starts_at":null,"pause_resumes_at":null,"pending_plan":null,"pending_plan_from":null,"lines":["A$380 a year, renews on 14 January."]}}"#
        case .demo:
            return #"{"id":"m-demo","email":"demo@example.com","email_verified":true,"apple_linked":false,"status":"active","is_demo":true,"access":true,"subscription":{"status":"comp","plan":null,"currency":null,"amount":null,"paid_through":null,"trial_ends_at":null,"grace_until":null,"pause_starts_at":null,"pause_resumes_at":null,"pending_plan":null,"pending_plan_from":null,"lines":["Complimentary membership."]}}"#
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

    /// The classes as the app decodes them.
    static var classList: [ClassSummary] {
        let json = #"{"classes":[\#(classes.map(summary).joined(separator: ","))]}"#
        return (try? JSONDecoder().decode(ClassesResponse.self, from: Data(json.utf8)).classes) ?? []
    }

    private static func quoted(_ value: String?) -> String {
        value.map { "\"\($0)\"" } ?? "null"
    }

    private static func fields(_ c: Item) -> String {
        #""id":"\#(c.id)","title":"\#(c.title)","type":"\#(c.type)","body_area":\#(quoted(c.area)),"duration_s":\#(c.seconds.map { String($0) } ?? "null"),"kit":\#(quoted(c.kit)),"published_at":\#(c.published)"#
    }

    private static func summary(_ c: Item) -> String {
        "{\(fields(c))}"
    }

    private static func detail(_ c: Item) -> String {
        #"{\#(fields(c)),"description":"Slow, steady work, at your own pace.","series_ids":[]}"#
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

/// A token store that forgets on quit, for the stand-in API.
final class MemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    init(_ token: String? = nil) {
        self.token = token
    }

    func read() -> String? { lock.withLock { token } }
    func write(_ token: String) throws { lock.withLock { self.token = token } }
    func delete() { lock.withLock { token = nil } }
}

extension Session {
    static func fixture(_ scenario: FixtureAPI.Scenario, token: String? = nil) -> Session {
        FixtureAPI.reset(scenario)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureAPI.self]
        return Session(tokens: MemoryTokenStore(token), urlSession: URLSession(configuration: config))
    }
}
#endif
