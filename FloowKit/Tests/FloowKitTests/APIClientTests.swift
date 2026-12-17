import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import FloowKit

@Suite struct TokenStoreTests {
    @Test func deletingIfStoredLeavesAnotherToken() throws {
        let store = MemoryTokenStore("new")
        store.delete(ifStored: "old")
        #expect(store.read() == "new")
        store.delete(ifStored: "new")
        #expect(store.read() == nil)
    }
}

private struct Recorded {
    let request: URLRequest
    let body: Data?
}

private final class StubState: @unchecked Sendable {
    private let lock = NSLock()
    private var reply: Result<(Int, String), URLError> = .success((200, "{}"))
    private var recorded: [Recorded] = []
    private var whileInFlight: (@Sendable () -> Void)?

    func set(_ reply: Result<(Int, String), URLError>, whileInFlight: (@Sendable () -> Void)? = nil) {
        lock.withLock { self.reply = reply; self.whileInFlight = whileInFlight; recorded = [] }
    }
    func take(_ request: URLRequest, _ body: Data?) -> Result<(Int, String), URLError> {
        lock.lock()
        recorded.append(Recorded(request: request, body: body))
        let reply = self.reply
        let whileInFlight = self.whileInFlight
        lock.unlock()
        whileInFlight?()
        return reply
    }
    var requests: [Recorded] { lock.withLock { recorded } }
}

private final class StubProtocol: URLProtocol {
    static let state = StubState()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        switch Self.state.take(request, Self.body(of: request)) {
        case .success(let (status, body)):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        }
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
}

enum ExpectedAuth {
    case signIn(String)
    case bearer
    case play(String)
}

@Suite(.serialized) struct APIClientTests {
    let tokens = MemoryTokenStore("tok")

    func client(_ kind: ClientKind = .ios) -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return APIClient(client: kind, tokens: tokens, session: URLSession(configuration: config))
    }

    func reply(_ body: String, status: Int = 200) {
        StubProtocol.state.set(.success((status, body)))
    }

    func expectRequest(_ method: String, _ path: String, query: String? = nil, auth: ExpectedAuth, body: JSONValue?,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        let requests = StubProtocol.state.requests
        #expect(requests.count == 1, sourceLocation: sourceLocation)
        guard let recorded = requests.last else { return }
        let request = recorded.request
        #expect(request.httpMethod == method, sourceLocation: sourceLocation)
        #expect(request.url?.scheme == "https", sourceLocation: sourceLocation)
        #expect(request.url?.host == API.baseURL.host, sourceLocation: sourceLocation)
        #expect(request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedPath } == path,
                sourceLocation: sourceLocation)
        #expect(request.url?.query == query, sourceLocation: sourceLocation)
        #expect(request.value(forHTTPHeaderField: "Origin") == nil, sourceLocation: sourceLocation)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil, sourceLocation: sourceLocation)
        switch auth {
        case .signIn(let client):
            #expect(request.value(forHTTPHeaderField: "X-Floow-Client") == client, sourceLocation: sourceLocation)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil, sourceLocation: sourceLocation)
        case .bearer:
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok", sourceLocation: sourceLocation)
            #expect(request.value(forHTTPHeaderField: "X-Floow-Client") == nil, sourceLocation: sourceLocation)
        case .play(let credential):
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Play \(credential)", sourceLocation: sourceLocation)
            #expect(request.value(forHTTPHeaderField: "X-Floow-Client") == nil, sourceLocation: sourceLocation)
        }
        if let body {
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json", sourceLocation: sourceLocation)
            #expect(recorded.body.flatMap { try? JSONValue.parse($0) } == body, sourceLocation: sourceLocation)
        } else {
            #expect((recorded.body ?? Data()).isEmpty, sourceLocation: sourceLocation)
        }
    }

    static let me = #"{"id":"m1","email":null,"email_verified":false,"apple_linked":true,"status":"active","is_demo":false,"access":true,"subscription":null}"#
    static let summary = #"{"id":"c1","title":"Flow","type":"strength","body_area":null,"duration_s":1200,"kit":null,"published_at":1765000000000}"#

    // MARK: Sign-in routes

    @Test func requestCode() async throws {
        reply(#"{"sent":true}"#)
        let sent = try await client().requestCode(CodeRequest(email: "a@example.com"))
        #expect(sent.sent)
        expectRequest("POST", "/api/auth/code/request", auth: .signIn("ios"), body: ["email": "a@example.com"])
    }

    @Test func verifyCodeStoresTheToken() async throws {
        tokens.delete()
        reply(#"{"token":"new","member":\#(Self.me)}"#)
        let signIn = try await client().verifyCode(CodeVerifyRequest(email: "a@example.com", code: "123456", label: "iPhone"))
        #expect(signIn.member.id == "m1")
        #expect(tokens.read() == "new")
        expectRequest("POST", "/api/auth/code/verify", auth: .signIn("ios"),
                      body: ["email": "a@example.com", "code": "123456", "label": "iPhone"])
    }

    @Test func appleNonce() async throws {
        reply(#"{"nonce":"n","expires_at":1765000000000}"#)
        let nonce = try await client().appleNonce(AppleNonceRequest(clientId: "com.floowstate.phone"))
        #expect(nonce == AppleNonce(nonce: "n", expiresAt: 1_765_000_000_000))
        expectRequest("POST", "/api/auth/apple/nonce", auth: .signIn("ios"), body: ["client_id": "com.floowstate.phone"])
    }

    @Test func signInWithAppleStoresTheToken() async throws {
        tokens.delete()
        reply(#"{"token":"apple","member":\#(Self.me),"created":true}"#)
        let signIn = try await client().signInWithApple(
            AppleSignInRequest(clientId: "cid", identityToken: "it", authorizationCode: "ac", nonce: "n"))
        #expect(signIn.created)
        #expect(tokens.read() == "apple")
        expectRequest("POST", "/api/auth/apple/native", auth: .signIn("ios"), body: [
            "client_id": "cid", "identity_token": "it", "authorization_code": "ac", "nonce": "n",
        ])
    }

    @Test func signInSendsTheClientItWasGiven() async throws {
        reply(#"{"sent":true}"#)
        _ = try await client(.tvos).requestCode(CodeRequest(email: "a@example.com"))
        expectRequest("POST", "/api/auth/code/request", auth: .signIn("tvos"), body: ["email": "a@example.com"])
    }

    // MARK: Member routes

    @Test func me() async throws {
        reply(Self.me)
        let me = try await client().me()
        #expect(me.id == "m1" && me.email == nil && me.subscription == nil)
        expectRequest("GET", "/api/me", auth: .bearer, body: nil)
    }

    @Test func today() async throws {
        reply(#"{"class":\#(Self.summary)}"#)
        let today = try await client().today()
        #expect(today.class?.type == .strength)
        expectRequest("GET", "/api/today", auth: .bearer, body: nil)
    }

    @Test func classesWithQuery() async throws {
        reply(#"{"classes":[\#(Self.summary)]}"#)
        let classes = try await client().classes(ClassesQuery(type: .bodyIntelligence, bodyArea: "hips & back"))
        #expect(classes.classes.map(\.id) == ["c1"])
        expectRequest("GET", "/api/classes", query: "type=body_intelligence&body_area=hips%20%26%20back", auth: .bearer, body: nil)
    }

    @Test func classesWithoutQuery() async throws {
        reply(#"{"classes":[]}"#)
        _ = try await client().classes()
        expectRequest("GET", "/api/classes", auth: .bearer, body: nil)
    }

    @Test func classDetail() async throws {
        reply(#"{"id":"c 1","title":"Flow","type":"sound","body_area":null,"duration_s":null,"kit":"mat","published_at":1,"description":null,"series_ids":["s1"]}"#)
        let detail = try await client().classDetail(id: "c 1")
        #expect(detail.seriesIds == ["s1"])
        expectRequest("GET", "/api/classes/c%201", auth: .bearer, body: nil)
    }

    @Test func play() async throws {
        reply(#"{"play_id":"p1","playback_id":"pb","playback_token":"pt","report_credential":"rc","expires_at":5}"#)
        let grant = try await client().play(classId: "c1", PlayRequest(casting: .airplay))
        #expect(grant.reportCredential == "rc")
        expectRequest("POST", "/api/play/c1", auth: .bearer, body: ["casting": "airplay"])
    }

    @Test func playWithoutCasting() async throws {
        reply(#"{"play_id":"p1","playback_id":"pb","playback_token":"pt","report_credential":"rc","expires_at":5}"#)
        _ = try await client().play(classId: "c1")
        expectRequest("POST", "/api/play/c1", auth: .bearer, body: [:])
    }

    @Test func reportPlay() async throws {
        reply(#"{"accepted":true}"#)
        let accepted = try await client().reportPlay(
            playId: "p1", credential: "rc", PlayReport(seq: 3, positionMs: 9000, playedMsDelta: 8000, final: true))
        #expect(accepted.accepted)
        expectRequest("POST", "/api/plays/p1/report", auth: .play("rc"), body: [
            "seq": .int(3), "position_ms": .int(9000), "played_ms_delta": .int(8000), "final": .bool(true),
        ])
    }

    @Test func practice() async throws {
        reply(#"{"history":[{"play_id":"p1","class_id":"c1","started_at":1,"played_ms":2,"completed":true}],"saved":["c2"],"progress":[{"class_id":"c3","position_ms":4}]}"#)
        let practice = try await client().practice()
        #expect(practice.saved == ["c2"] && practice.progress.first?.positionMs == 4)
        expectRequest("GET", "/api/practice", auth: .bearer, body: nil)
    }

    @Test func progress() async throws {
        reply(#"{"position_ms":null,"finished":false}"#)
        let progress = try await client().progress(classId: "c1")
        #expect(progress == Progress(positionMs: nil, finished: false))
        expectRequest("GET", "/api/progress/c1", auth: .bearer, body: nil)
    }

    @Test func save() async throws {
        reply(#"{"saved":true}"#)
        #expect(try await client().save(classId: "c1").saved)
        expectRequest("PUT", "/api/saved/c1", auth: .bearer, body: [:])
    }

    @Test func unsave() async throws {
        reply(#"{"saved":false}"#)
        #expect(try await client().unsave(classId: "c1").saved == false)
        expectRequest("DELETE", "/api/saved/c1", auth: .bearer, body: nil)
    }

    @Test func devices() async throws {
        reply(#"{"devices":[{"id":"d1","client":"tv_web","label":null,"created_at":1,"last_seen_at":2,"current":false}]}"#)
        let devices = try await client().devices()
        #expect(devices.devices.first?.client == .tvWeb)
        expectRequest("GET", "/api/account/devices", auth: .bearer, body: nil)
    }

    @Test func signOutDevice() async throws {
        reply(#"{"signed_out":true}"#)
        #expect(try await client().signOutDevice(sessionId: "d1").signedOut)
        expectRequest("DELETE", "/api/account/devices/d1", auth: .bearer, body: nil)
        #expect(tokens.read() == "tok")
    }

    @Test func signOutClearsTheToken() async throws {
        reply(#"{"signed_out":true}"#)
        #expect(try await client().signOut().signedOut)
        expectRequest("POST", "/api/auth/sign-out", auth: .bearer, body: [:])
        #expect(tokens.read() == nil)
    }

    @Test func signOutEverywhere() async throws {
        reply(#"{"signed_out":3}"#)
        #expect(try await client().signOutEverywhere().signedOut == 3)
        expectRequest("POST", "/api/auth/sign-out-everywhere", auth: .bearer, body: [:])
    }

    @Test func requestStepUp() async throws {
        reply(#"{"sent":true}"#)
        #expect(try await client().requestStepUp().sent)
        expectRequest("POST", "/api/auth/step-up/request", auth: .bearer, body: [:])
    }

    @Test func verifyStepUp() async throws {
        reply(#"{"step_up_until":99}"#)
        #expect(try await client().verifyStepUp(CodeBody(code: "123456")).stepUpUntil == 99)
        expectRequest("POST", "/api/auth/step-up/verify", auth: .bearer, body: ["code": "123456"])
    }

    @Test func proveApple() async throws {
        reply(#"{"proof_until":77}"#)
        let proof = try await client().proveApple(
            AppleProofRequest(purpose: .stepUp, clientId: "cid", identityToken: "it", authorizationCode: "ac", nonce: "n"))
        #expect(proof.proofUntil == 77)
        expectRequest("POST", "/api/account/apple/native", auth: .bearer, body: [
            "purpose": "step_up", "client_id": "cid", "identity_token": "it", "authorization_code": "ac", "nonce": "n",
        ])
    }

    @Test func deleteAccountOffersCancelInstead() async throws {
        reply(#"{"cancel_instead":{"until":5,"line":"Your access runs to 5 January."}}"#)
        let result = try await client().deleteAccount(DeleteAccountRequest())
        #expect(result == .cancelInstead(CancelInstead(until: 5, line: "Your access runs to 5 January.")))
        expectRequest("POST", "/api/account/delete", auth: .bearer, body: [:])
    }

    @Test func deleteAccountWithNullCancelInstead() async throws {
        reply(#"{"cancel_instead":null}"#)
        #expect(try await client().deleteAccount(DeleteAccountRequest()) == .cancelInstead(nil))
    }

    @Test func deleteAccountConfirmed() async throws {
        reply(#"{"status":"deleting"}"#, status: 202)
        #expect(try await client().deleteAccount(DeleteAccountRequest(confirm: true)) == .deleting)
        expectRequest("POST", "/api/account/delete", auth: .bearer, body: ["confirm": .bool(true)])
    }

    @Test func sendMessageAboutAClass() async throws {
        reply(#"{"id":"msg1"}"#, status: 201)
        let created = try await client().sendMessage(MessageRequest(kind: .class, classId: "c1", body: "Hello"))
        #expect(created.id == "msg1")
        expectRequest("POST", "/api/messages", auth: .bearer, body: ["kind": "class", "class_id": "c1", "body": "Hello"])
    }

    @Test func sendGeneralMessage() async throws {
        reply(#"{"id":"msg2"}"#, status: 201)
        #expect(try await client().sendMessage(MessageRequest(kind: .general, body: "Hi")).id == "msg2")
        expectRequest("POST", "/api/messages", auth: .bearer, body: ["kind": "general", "body": "Hi"])
    }

    @Test func sendMessageRefusedForTheDemoAccount() async throws {
        reply(#"{"error":"demo_account"}"#, status: 403)
        await #expect(throws: APIError(status: 403, code: "demo_account")) {
            try await client().sendMessage(MessageRequest(kind: .general, body: "Hi"))
        }
    }

    @Test func sendEvent() async throws {
        reply("{}", status: 202)
        try await client().send(.endScreen(EndScreenProps(classId: "c1", choice: .next)))
        expectRequest("POST", "/api/events", auth: .bearer, body: [
            "name": "end_screen", "props": ["class_id": "c1", "choice": "next"],
        ])
    }

    // MARK: Errors and the stored token

    @Test func errorsCarryStatusAndCode() async throws {
        reply(#"{"error":"no_access"}"#, status: 403)
        await #expect(throws: APIError(status: 403, code: "no_access")) {
            try await client().play(classId: "c1")
        }
        #expect(tokens.read() == "tok")
    }

    @Test func anErrorBodyThatIsNotJSONHasNoCode() async throws {
        reply("<html>Bad gateway</html>", status: 502)
        await #expect(throws: APIError(status: 502, code: nil)) {
            try await client().me()
        }
        #expect(tokens.read() == "tok")
    }

    @Test func sessionRevokedClearsTheToken() async throws {
        reply(#"{"error":"session_revoked"}"#, status: 401)
        await #expect(throws: APIError(status: 401, code: "session_revoked")) {
            try await client().me()
        }
        #expect(tokens.read() == nil)
    }

    @Test func sessionRevokedTellsTheAppEvenWhenTheCallerIgnoresTheError() async throws {
        final class Heard: @unchecked Sendable {
            let lock = NSLock()
            var count = 0
        }
        let heard = Heard()
        let api = client()
        let watch = NotificationCenter.default.addObserver(forName: APIClient.sessionRevoked, object: api, queue: nil) { _ in
            heard.lock.withLock { heard.count += 1 }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        reply(#"{"error":"session_revoked"}"#, status: 401)
        try? await api.send(.castStart(CastStartProps(classId: "c1", target: .chromecast)))
        #expect(heard.lock.withLock { heard.count } == 1)
        // Another client's answer, and any other error, say nothing
        reply(#"{"error":"session_invalid"}"#, status: 401)
        _ = try? await api.me()
        try tokens.write("tok")
        reply(#"{"error":"session_revoked"}"#, status: 401)
        _ = try? await client().me()
        #expect(heard.lock.withLock { heard.count } == 1)
    }

    @Test func sessionRevokedKeepsATokenStoredSinceTheRequestWasSent() async throws {
        let tokens = tokens
        StubProtocol.state.set(.success((401, #"{"error":"session_revoked"}"#)), whileInFlight: { try? tokens.write("new") })
        await #expect(throws: APIError(status: 401, code: "session_revoked")) {
            try await client().me()
        }
        #expect(tokens.read() == "new")
    }

    @Test func sessionRevokedOnAPlayReportKeepsTheToken() async throws {
        try tokens.write("new")
        reply(#"{"error":"session_revoked"}"#, status: 401)
        await #expect(throws: APIError(status: 401, code: "session_revoked")) {
            try await client().reportPlay(playId: "p1", credential: "rc", PlayReport(seq: 1, positionMs: 0, playedMsDelta: 0))
        }
        #expect(tokens.read() == "new")
    }

    @Test(arguments: [
        (401, "session_invalid"), (401, "session_missing"), (403, "deleting"), (500, "internal"), (503, "maintenance"),
    ])
    func otherErrorsKeepTheToken(status: Int, code: String) async throws {
        reply(#"{"error":"\#(code)"}"#, status: status)
        await #expect(throws: APIError(status: status, code: code)) {
            try await client().me()
        }
        #expect(tokens.read() == "tok")
    }

    @Test func networkErrorsKeepTheToken() async throws {
        StubProtocol.state.set(.failure(URLError(.notConnectedToInternet)))
        await #expect(throws: URLError.self) {
            try await client().me()
        }
        #expect(tokens.read() == "tok")
    }
}
