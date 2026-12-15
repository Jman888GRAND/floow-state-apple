import AuthenticationServices
import UIKit

struct AppleCredential: Sendable {
    let identityToken: String
    let authorizationCode: String
}

extension AppleCredential {
    init?(_ authorization: ASAuthorization) {
        let credential = authorization.credential as? ASAuthorizationAppleIDCredential
        guard let token = credential?.identityToken.flatMap({ String(data: $0, encoding: .utf8) }),
              let code = credential?.authorizationCode.flatMap({ String(data: $0, encoding: .utf8) }) else { return nil }
        self.init(identityToken: token, authorizationCode: code)
    }
}

enum AppleID {
    /// The app's bundle identifier is its Sign in with Apple client ID.
    static var clientId: String { Bundle.main.bundleIdentifier ?? "com.floowstate.phone" }

    /// The API compares the identity token's nonce claim with the nonce it issued, so Apple is given that nonce
    /// unchanged, not hashed (the API contract, POST /api/auth/apple/nonce).
    static func configure(_ request: ASAuthorizationAppleIDRequest, nonce: String) {
        request.requestedScopes = [.email]
        request.nonce = nonce
    }

    static func request(nonce: String) -> ASAuthorizationAppleIDRequest {
        let request = ASAuthorizationAppleIDProvider().createRequest()
        configure(request, nonce: nonce)
        return request
    }
}

struct AppleCredentialMissing: Error {}

/// Shows Apple's sheet for one request and hands back the identity token and authorisation code.
@MainActor
final class AppleAuthorizer: NSObject {
    private var continuation: CheckedContinuation<AppleCredential, any Error>?
    private var controller: ASAuthorizationController?

    func perform(_ request: ASAuthorizationAppleIDRequest) async throws -> AppleCredential {
        continuation?.resume(throwing: CancellationError())
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        self.controller = controller
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            controller.performRequests()
        }
    }

    private func finish(_ result: Result<AppleCredential, any Error>) {
        continuation?.resume(with: result)
        continuation = nil
        controller = nil
    }
}

extension AppleAuthorizer: @preconcurrency ASAuthorizationControllerDelegate {
    func authorizationController(controller: ASAuthorizationController,
                                 didCompleteWithAuthorization authorization: ASAuthorization) {
        guard let credential = AppleCredential(authorization) else {
            finish(.failure(AppleCredentialMissing()))
            return
        }
        finish(.success(credential))
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: any Error) {
        finish(.failure(error))
    }
}

extension AppleAuthorizer: @preconcurrency ASAuthorizationControllerPresentationContextProviding {
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}

extension Error {
    var isAppleCancel: Bool {
        (self as? ASAuthorizationError)?.code == .canceled
    }
}
