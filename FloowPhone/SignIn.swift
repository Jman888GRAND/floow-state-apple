import AuthenticationServices
import FloowKit
import Observation
import SwiftUI

@MainActor @Observable
final class SignInModel {
    enum Step { case start, code }

    var email = ""
    var code = ""
    var step = Step.start
    var sent = ""
    var emailError: String?
    var codeError: String?
    var appleError: String?
    var busy = false

    private static let onHold = "We're checking your account after a service restore. Sign in with the email address you changed to most recently. If you can't, email hello@floowstatestudio.com."
    private static let messages = [
        "email_invalid": "Enter an email address like name@example.com.",
        "rate_limited": "Too many codes requested. Try again later.",
        "code_invalid": "That code is not right or has expired. Check the latest email, or send a new code.",
        "too_many_tries": "Too many wrong codes. Send a new code and try again.",
        "account_on_hold": onHold,
    ]

    private var address: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    func sendCode(_ session: Session) async {
        emailError = nil
        guard address.contains("@") else {
            emailError = Self.messages["email_invalid"]
            return
        }
        busy = true
        defer { busy = false }
        do {
            _ = try await session.api.requestCode(CodeRequest(email: address))
            sent = "We sent a code to \(address)."
            appleError = nil
            step = .code
        } catch {
            emailError = session.line(for: error, Self.messages, otherwise: Lines.generic)
        }
    }

    func verify(_ session: Session) async {
        codeError = nil
        busy = true
        defer { busy = false }
        do {
            _ = try await session.api.verifyCode(CodeVerifyRequest(email: address, code: code.filter { $0.isASCII && $0.isNumber }))
            session.didSignIn()
        } catch {
            codeError = session.line(for: error, Self.messages, otherwise: Lines.generic)
        }
    }

    func restart() {
        step = .start
        code = ""
        codeError = nil
    }

    /// The nonce for the next Sign in with Apple. Apple's button sets up its request without waiting, so the nonce is
    /// fetched beforehand, and again once the API has spent it.
    private(set) var appleNonce: String?

    func prepareApple(_ session: Session) async {
        do {
            appleNonce = try await session.api.appleNonce(AppleNonceRequest(clientId: AppleID.clientId)).nonce
        } catch {
            appleError = session.line(for: error, ["not_configured": "Sign in with Apple is not available yet. Use your email."],
                                      otherwise: "Sign in with Apple did not start. Try again, or use your email.")
        }
    }

    func configure(_ request: ASAuthorizationAppleIDRequest) {
        AppleID.configure(request, nonce: appleNonce ?? "")
    }

    func signInWithApple(_ session: Session, _ credential: AppleCredential) async {
        guard let nonce = appleNonce else { return }
        appleNonce = nil
        appleError = nil
        busy = true
        defer { busy = false }
        do {
            _ = try await session.api.signInWithApple(AppleSignInRequest(
                clientId: AppleID.clientId, identityToken: credential.identityToken,
                authorizationCode: credential.authorizationCode, nonce: nonce))
            session.didSignIn()
        } catch {
            appleError = session.line(for: error, ["account_on_hold": Self.onHold],
                                      otherwise: "Sign in with Apple did not work. Try again, or use your email.")
            await prepareApple(session)
        }
    }

    /// Apple's sheet ended without a sign-in. The nonce was not spent, so it stays for the next try.
    func appleFailed(_ error: any Error) {
        if !error.isAppleCancel {
            appleError = "Sign in with Apple did not work. Try again, or use your email."
        }
    }
}

struct SignInView: View {
    @Environment(Session.self) private var session
    @State private var model = SignInModel()

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Sign in").pageTitle()
                if let line = model.appleError {
                    Text(line).smallText()
                }
                switch model.step {
                case .start:
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Email").fieldLabel()
                            TextField("", text: $model.email)
                                .textContentType(.emailAddress)
                                .keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.send)
                                .onSubmit { Task { await model.sendCode(session) } }
                                .field()
                                .accessibilityLabel("Email")
                        }
                        if let line = model.emailError {
                            Text(line).smallText()
                        }
                        Button("Send code") { Task { await model.sendCode(session) } }
                            .buttonStyle(.primary)
                            .disabled(model.busy)
                        // Apple's own button, black to sit with the ink buttons
                        SignInWithAppleButton(.signIn) { request in
                            model.configure(request)
                        } onCompletion: { result in
                            switch result {
                            case .success(let authorization):
                                guard let credential = AppleCredential(authorization) else {
                                    model.appleFailed(AppleCredentialMissing())
                                    return
                                }
                                Task { await model.signInWithApple(session, credential) }
                            case .failure(let error):
                                model.appleFailed(error)
                            }
                        }
                        .signInWithAppleButtonStyle(.black)
                        .frame(height: 48)
                        .disabled(model.busy || model.appleNonce == nil)
                        .task { if model.appleNonce == nil { await model.prepareApple(session) } }
                    }
                case .code:
                    VStack(alignment: .leading, spacing: 16) {
                        Text(model.sent).bodyText()
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Code").fieldLabel()
                            TextField("", text: $model.code)
                                .keyboardType(.numberPad)
                                .textContentType(.oneTimeCode)
                                .field()
                                .accessibilityLabel("Code")
                        }
                        if let line = model.codeError {
                            Text(line).smallText()
                        }
                        Button("Sign in") { Task { await model.verify(session) } }
                            .buttonStyle(.primary)
                            .disabled(model.busy)
                        Button("Use a different email") { model.restart() }
                            .buttonStyle(.textLink)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Palette.ground.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) {
            Wordmark()
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(Palette.ground)
        }
    }
}
