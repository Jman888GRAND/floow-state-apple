import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A non-2xx answer from the API. `code` is the body's `{"error": code}`, or nil when the body was not that.
public struct APIError: Error, Equatable, Sendable {
    public let status: Int
    public let code: String?
}

public enum DeleteAccountResult: Equatable, Sendable {
    /// Not deleted: the member may cancel instead, until the given time.
    case cancelInstead(CancelInstead?)
    case deleting
}

public final class APIClient: Sendable {
    /// Posted, with this client as the object, after any call the API answered session_revoked, including calls whose
    /// caller ignores the error, so the app can sign out once its stored token is gone.
    public static let sessionRevoked = Notification.Name("FloowKit.APIClient.sessionRevoked")

    private let client: ClientKind
    private let tokens: any TokenStore
    private let session: URLSession

    /// `client` is what the sign-in routes are told this app is (`ios` or `tvos`).
    public init(client: ClientKind, tokens: any TokenStore, session: URLSession = .shared) {
        self.client = client
        self.tokens = tokens
        self.session = session
    }

    private struct ErrorBody: Decodable {
        let error: String
    }

    private enum Auth {
        case signIn
        case member
        case play(credential: String)
    }

    // MARK: Sign-in

    public func requestCode(_ body: CodeRequest) async throws -> Sent {
        try await call("POST", "/api/auth/code/request", body: body, auth: .signIn)
    }

    public func verifyCode(_ body: CodeVerifyRequest) async throws -> CodeSignIn {
        let signIn: CodeSignIn = try await call("POST", "/api/auth/code/verify", body: body, auth: .signIn)
        try tokens.write(signIn.token)
        return signIn
    }

    public func appleNonce(_ body: AppleNonceRequest) async throws -> AppleNonce {
        try await call("POST", "/api/auth/apple/nonce", body: body, auth: .signIn)
    }

    public func signInWithApple(_ body: AppleSignInRequest) async throws -> AppleSignIn {
        let signIn: AppleSignIn = try await call("POST", "/api/auth/apple/native", body: body, auth: .signIn)
        try tokens.write(signIn.token)
        return signIn
    }

    // MARK: Member

    public func me() async throws -> Me {
        try await call("GET", "/api/me")
    }

    public func today() async throws -> Today {
        try await call("GET", "/api/today")
    }

    public func classes(_ query: ClassesQuery = ClassesQuery()) async throws -> ClassesResponse {
        var items: [(String, String)] = []
        if let type = query.type { items.append(("type", type.rawValue)) }
        if let bodyArea = query.bodyArea { items.append(("body_area", bodyArea)) }
        return try await call("GET", "/api/classes", query: items)
    }

    public func classDetail(id: String) async throws -> ClassDetail {
        try await call("GET", "/api/classes/\(encode(id))")
    }

    public func play(classId: String, _ body: PlayRequest = PlayRequest()) async throws -> PlayGrant {
        try await call("POST", "/api/play/\(encode(classId))", body: body)
    }

    public func reportPlay(playId: String, credential: String, _ report: PlayReport) async throws -> PlayReportAccepted {
        try await call("POST", "/api/plays/\(encode(playId))/report", body: report, auth: .play(credential: credential))
    }

    public func practice() async throws -> Practice {
        try await call("GET", "/api/practice")
    }

    public func progress(classId: String) async throws -> Progress {
        try await call("GET", "/api/progress/\(encode(classId))")
    }

    public func save(classId: String) async throws -> Saved {
        try await call("PUT", "/api/saved/\(encode(classId))", body: EmptyObject())
    }

    public func unsave(classId: String) async throws -> Saved {
        try await call("DELETE", "/api/saved/\(encode(classId))")
    }

    public func devices() async throws -> DevicesResponse {
        try await call("GET", "/api/account/devices")
    }

    public func signOutDevice(sessionId: String) async throws -> SignedOut {
        try await call("DELETE", "/api/account/devices/\(encode(sessionId))")
    }

    /// Ends this session and forgets its token.
    public func signOut() async throws -> SignedOut {
        let signedOut: SignedOut = try await call("POST", "/api/auth/sign-out", body: EmptyObject())
        tokens.delete()
        return signedOut
    }

    public func signOutEverywhere() async throws -> SignedOutEverywhere {
        try await call("POST", "/api/auth/sign-out-everywhere", body: EmptyObject())
    }

    public func requestStepUp() async throws -> Sent {
        try await call("POST", "/api/auth/step-up/request", body: EmptyObject())
    }

    public func verifyStepUp(_ body: CodeBody) async throws -> StepUp {
        try await call("POST", "/api/auth/step-up/verify", body: body)
    }

    public func proveApple(_ body: AppleProofRequest) async throws -> AppleProof {
        try await call("POST", "/api/account/apple/native", body: body)
    }

    public func deleteAccount(_ body: DeleteAccountRequest) async throws -> DeleteAccountResult {
        let (status, data) = try await send("POST", "/api/account/delete", query: [], body: body, auth: .member)
        if status == 202 {
            _ = try JSONDecoder().decode(DeleteAccountAccepted.self, from: data)
            return .deleting
        }
        return .cancelInstead(try JSONDecoder().decode(DeleteAccountResponse.self, from: data).cancelInstead)
    }

    public func sendMessage(_ body: MessageRequest) async throws -> MessageCreated {
        try await call("POST", "/api/messages", body: body)
    }

    public func send(_ event: Event) async throws {
        let _: EmptyObject = try await call("POST", "/api/events", body: event)
    }

    // MARK: Transport

    private func call<Response: Decodable>(_ method: String, _ path: String, query: [(String, String)] = [],
                                           body: (any Encodable)? = nil, auth: Auth = .member) async throws -> Response {
        let (_, data) = try await send(method, path, query: query, body: body, auth: auth)
        return try JSONDecoder().decode(Response.self, from: data)
    }

    private func send(_ method: String, _ path: String, query: [(String, String)], body: (any Encodable)?,
                      auth: Auth) async throws -> (Int, Data) {
        var components = URLComponents(url: API.baseURL, resolvingAgainstBaseURL: false)!
        components.percentEncodedPath = path
        if !query.isEmpty {
            components.percentEncodedQuery = query.map { "\($0)=\(encode($1))" }.joined(separator: "&")
        }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        var sentToken: String?
        switch auth {
        case .signIn:
            request.setValue(client.rawValue, forHTTPHeaderField: "X-Floow-Client")
        case .member:
            sentToken = tokens.read()
            if let sentToken { request.setValue("Bearer \(sentToken)", forHTTPHeaderField: "Authorization") }
        case .play(let credential):
            request.setValue("Play \(credential)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }

        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(status) else {
            let code = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error
            // Only the revoked token goes: a sign-in may have stored a new one while this request was out.
            if status == 401 && code == "session_revoked", let sentToken {
                tokens.delete(ifStored: sentToken)
                NotificationCenter.default.post(name: Self.sessionRevoked, object: self)
            }
            throw APIError(status: status, code: code)
        }
        return (status, data)
    }

    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? value
    }

}
