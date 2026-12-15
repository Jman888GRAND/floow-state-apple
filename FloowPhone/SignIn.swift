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
    private static let messages = Lines.with([
        "email_invalid": "Enter an email address like name@example.com.",
        "account_on_hold": onHold,
        // On iOS this means a spent code or the address's hourly limit, when even a new code is refused
        "too_many_tries": "Too many wrong codes. Send a new code. If that one does not work either, try again in an hour.",
    ])

    private var address: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    private let wait: @MainActor (Duration) async throws -> Void

    init(wait: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.wait = wait
    }

    /// Send a new code waits 30 seconds after each code is sent
    private var resendWaited = false
    @ObservationIgnored private var resendWait: Task<Void, Never>?

    var canResend: Bool { resendWaited && !busy }

    func sendCode(_ session: Session) async {
        emailError = nil
        guard address.contains("@") else {
            show(\.emailError, Self.messages["email_invalid"] ?? Lines.generic)
            return
        }
        busy = true
        defer { busy = false }
        do {
            _ = try await session.api.requestCode(CodeRequest(email: address))
            codeSent("We sent a code to \(address).")
            appleError = nil
            step = .code
        } catch {
            show(\.emailError, session.line(for: error, Self.messages, otherwise: Lines.generic))
        }
    }

    func resend(_ session: Session) async {
        codeError = nil
        busy = true
        defer { busy = false }
        do {
            _ = try await session.api.requestCode(CodeRequest(email: address))
            code = ""
            codeSent("We sent a new code to \(address).")
        } catch {
            show(\.codeError, session.line(for: error, Self.messages, otherwise: Lines.generic))
        }
    }

    private func codeSent(_ line: String) {
        sent = line
        announce(line)
        resendWaited = false
        resendWait?.cancel()
        resendWait = Task { [weak self, wait] in
            try? await wait(.seconds(30))
            guard !Task.isCancelled else { return }
            self?.resendWaited = true
        }
    }

    /// Shows an error line, and has VoiceOver read it when it is new.
    private func show(_ line: ReferenceWritableKeyPath<SignInModel, String?>, _ text: String) {
        if self[keyPath: line] != text { announce(text) }
        self[keyPath: line] = text
    }

    func verify(_ session: Session) async {
        codeError = nil
        busy = true
        defer { busy = false }
        do {
            _ = try await session.api.verifyCode(CodeVerifyRequest(email: address, code: code.filter { $0.isASCII && $0.isNumber }))
            session.didSignIn()
        } catch {
            show(\.codeError, session.line(for: error, Self.messages, otherwise: Lines.generic))
        }
    }

    func restart() {
        step = .start
        code = ""
        codeError = nil
    }

    /// The nonce for the next Sign in with Apple. Apple's button sets up its request without waiting, so the nonce is
    /// fetched beforehand, and again once the API has spent it or it has run out.
    private(set) var appleNonce: String?
    private var appleExpiresAt = 0
    /// The nonce in the request Apple's sheet is answering: a refresh meanwhile does not change it
    private var requestNonce: String?
    /// The last nonce fetch failed: the screen offers to try again
    private(set) var appleRetry = false
    /// The failure passes by itself, so the screen asks again every 5 seconds
    private var applePolls = false

    /// A nonce this close to running out counts as spent, so Apple's sheet has time to finish with it.
    private static let nonceMarginMs = 60_000

    private static var nowMs: Int { Int(Date().timeIntervalSince1970 * 1000) }

    /// How long the current nonce stays usable; nil when there is none.
    var appleNonceLeft: Duration? {
        appleNonce.map { _ in .milliseconds(max(0, appleExpiresAt - Self.nonceMarginMs - Self.nowMs)) }
    }

    /// How long until the next nonce fetch: as the current one runs out, or 5 seconds after a network or server
    /// failure. Nil after a rate limit (the member retries) or when Sign in with Apple is not set up.
    var appleNextFetch: Duration? {
        if let left = appleNonceLeft { return max(left, .seconds(5)) }
        return applePolls ? .seconds(5) : nil
    }

    /// Fetches a nonce unless the current one is still usable.
    func prepareApple(_ session: Session) async {
        if appleNonce != nil, appleExpiresAt - Self.nonceMarginMs > Self.nowMs { return }
        appleNonce = nil
        do {
            let issued = try await session.api.appleNonce(AppleNonceRequest(clientId: AppleID.clientId))
            appleExpiresAt = issued.expiresAt
            appleNonce = issued.nonce
            applePolls = false
            if appleRetry {
                appleRetry = false
                appleError = nil
            }
        } catch {
            // A lost connection or a server error passes, so it is asked again; after too many tries the member tries
            // again when ready; not_configured stays until Sign in with Apple is set up
            if let error = error as? APIError {
                applePolls = error.status >= 500 && error.code != "not_configured"
                appleRetry = applePolls || error.status == 429
            } else {
                applePolls = true
                appleRetry = true
            }
            show(\.appleError, session.line(for: error, Lines.with(["not_configured": "Sign in with Apple is not available yet. Use your email."]),
                                            otherwise: "Sign in with Apple did not start. Try again, or use your email."))
        }
    }

    func configure(_ request: ASAuthorizationAppleIDRequest) {
        requestNonce = appleNonce
        AppleID.configure(request, nonce: appleNonce ?? "")
    }

    func signInWithApple(_ session: Session, _ credential: AppleCredential) async {
        guard let nonce = requestNonce else { return }
        requestNonce = nil
        if appleNonce == nonce { appleNonce = nil }
        appleError = nil
        busy = true
        defer { busy = false }
        do {
            _ = try await session.api.signInWithApple(AppleSignInRequest(
                clientId: AppleID.clientId, identityToken: credential.identityToken,
                authorizationCode: credential.authorizationCode, nonce: nonce))
            session.didSignIn()
        } catch {
            show(\.appleError, session.line(for: error, ["account_on_hold": Self.onHold],
                                            otherwise: "Sign in with Apple did not work. Try again, or use your email."))
            await prepareApple(session)
        }
    }

    /// Apple's sheet ended without a sign-in. The nonce was not spent, so it stays for the next try.
    func appleFailed(_ error: any Error) {
        if !error.isAppleCancel {
            show(\.appleError, "Sign in with Apple did not work. Try again, or use your email.")
        }
    }
}

struct SignInView: View {
    @Environment(Session.self) private var session
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = SignInModel()
    @FocusState private var codeFocused: Bool
    @AccessibilityFocusState private var failed: Failed?

    private enum Failed { case email, code }

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Sign in").pageTitle()
                if let line = model.appleError {
                    ErrorBox(line: line, retry: model.appleRetry ? retryApple : nil)
                }
                switch model.step {
                case .start:
                    VStack(alignment: .leading, spacing: 16) {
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
                        .frame(maxWidth: .infinity, minHeight: 48, maxHeight: 48)
                        // Square like the ink buttons: black fills the corners Apple's button rounds
                        .background(Color.black)
                        .disabled(model.busy || model.appleNonce == nil)
                        .task {
                            // Keeps a usable nonce ready: a new one as each runs out, and again after a failure that
                            // passes by itself. While it waits on Try again it only checks back, so a nonce fetched
                            // from Try again is kept fresh too.
                            await model.prepareApple(session)
                            while (try? await Task.sleep(for: model.appleNextFetch ?? .seconds(5))) != nil {
                                if model.appleNextFetch != nil { await model.prepareApple(session) }
                            }
                        }
                        .onChange(of: scenePhase) { _, phase in
                            // A nonce can run out while the app is in the background
                            if phase == .active { Task { await model.prepareApple(session) } }
                        }
                        HStack(spacing: 16) {
                            Hairline()
                            Text("or").smallText()
                            Hairline()
                        }
                        Text("Sign in with the email your membership uses.")
                            .bodyText()
                            .fixedSize(horizontal: false, vertical: true)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Email").fieldLabel()
                            TextField("", text: $model.email)
                                .textContentType(.emailAddress)
                                .keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.send)
                                .onSubmit { Task { await sendCode() } }
                                .field()
                                .accessibilityLabel("Email")
                        }
                        if let line = model.emailError {
                            Text(line).smallText()
                                .accessibilityFocused($failed, equals: .email)
                        }
                        Button { Task { await sendCode() } } label: {
                            Text("Send code").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.primary)
                        .disabled(model.busy)
                    }
                case .code:
                    VStack(alignment: .leading, spacing: 16) {
                        Text(model.sent).bodyText()
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Code").fieldLabel()
                            TextField("", text: $model.code)
                                .keyboardType(.numberPad)
                                .textContentType(.oneTimeCode)
                                .focused($codeFocused)
                                .field()
                                .accessibilityLabel("Code")
                        }
                        if let line = model.codeError {
                            Text(line).smallText()
                                .accessibilityFocused($failed, equals: .code)
                        }
                        Button {
                            Task {
                                await model.verify(session)
                                if model.codeError != nil { failed = .code }
                            }
                        } label: {
                            Text("Sign in").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.primary)
                        .disabled(model.busy)
                        Button("Send a new code") {
                            Task {
                                await model.resend(session)
                                if model.codeError == nil { codeFocused = true } else { failed = .code }
                            }
                        }
                        .buttonStyle(.textLink)
                        .disabled(!model.canResend)
                        // The text link has no look of its own for disabled
                        .opacity(model.canResend ? 1 : 0.4)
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

    /// VoiceOver moves to the error after every failed try, the same error again included
    private func sendCode() async {
        await model.sendCode(session)
        if model.emailError != nil { failed = .email }
    }

    private func retryApple() {
        Task { await model.prepareApple(session) }
    }
}
