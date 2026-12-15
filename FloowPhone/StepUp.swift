import FloowKit
import Observation
import SwiftUI

/// "Confirm it's you": a fresh email code, or a fresh Apple sign-in whenever Apple is linked, before the API lets a
/// member sign out a device or delete the account.
@MainActor @Observable
final class StepUp {
    var shown = false
    var sent = ""
    var showCode = true
    var showApple = false
    var code = ""
    var errorLine: String?
    var busy = false
    @ObservationIgnored private var settle: CheckedContinuation<Bool, Never>?

    /// Runs `run`; if the API wants a fresh step-up first, asks for one and runs it once more. Nil: the member
    /// stopped.
    func guarded<T>(_ session: Session, me: Me, _ run: @MainActor () async throws -> T) async throws -> T? {
        do {
            return try await run()
        } catch let error as APIError where error.code == "step_up_required" {
            guard try await ask(session, me) else { return nil }
            return try await run()
        }
    }

    private func ask(_ session: Session, _ me: Me) async throws -> Bool {
        // A linked Apple ID also covers a confirmed email that has stopped arriving, and a code that could not be sent
        var useCode = !(me.appleLinked && !me.emailVerified)
        var notSent: (any Error)?
        if useCode {
            do {
                _ = try await session.api.requestStepUp()
            } catch {
                guard me.appleLinked, let apiError = error as? APIError else { throw error }
                useCode = false
                if apiError.code != "email_unverified" { notSent = error }
            }
        }
        let email = me.email ?? ""
        sent = notSent != nil ? "We could not send a code to \(email). Confirm with Apple to carry on."
            : !useCode ? "Your account has no confirmed email, so confirm with Apple to carry on."
            : me.appleLinked ? "We sent a code to \(email). Enter it, or confirm with Apple, to carry on."
            : "We sent a code to \(email). Enter it to carry on."
        showCode = useCode
        showApple = me.appleLinked
        code = ""
        errorLine = notSent.map { session.line(for: $0, Lines.account, otherwise: Lines.generic) }
        shown = true
        return await withCheckedContinuation { settle = $0 }
    }

    func finish(_ ok: Bool) {
        settle?.resume(returning: ok)
        settle = nil
        shown = false
    }

    func confirm(_ session: Session) async {
        errorLine = nil
        busy = true
        defer { busy = false }
        do {
            _ = try await session.api.verifyStepUp(CodeBody(code: code.filter { $0.isASCII && $0.isNumber }))
            finish(true)
        } catch {
            errorLine = session.line(for: error, Lines.account, otherwise: Lines.generic)
        }
    }

    func confirmWithApple(_ session: Session) async {
        errorLine = nil
        busy = true
        defer { busy = false }
        do {
            let nonce = try await session.api.appleNonce(AppleNonceRequest(clientId: AppleID.clientId))
            let credential = try await session.apple.perform(AppleID.request(nonce: nonce.nonce))
            _ = try await session.api.proveApple(AppleProofRequest(
                purpose: .stepUp, clientId: AppleID.clientId, identityToken: credential.identityToken,
                authorizationCode: credential.authorizationCode, nonce: nonce.nonce))
            finish(true)
        } catch let error where error.isAppleCancel {
            // The member closed Apple's sheet
        } catch {
            var own = Lines.account
            own["not_configured"] = "Confirming with Apple is not available right now. Please try again later."
            errorLine = session.line(for: error, own, otherwise: Lines.generic)
        }
    }
}

struct StepUpView: View {
    @Environment(Session.self) private var session

    var body: some View {
        @Bindable var stepUp = session.stepUp
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Confirm it's you").sectionTitle()
                Text(stepUp.sent).bodyText()
                if stepUp.showCode {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Code").fieldLabel()
                        TextField("", text: $stepUp.code)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .field()
                            .accessibilityLabel("Code")
                    }
                }
                if let line = stepUp.errorLine {
                    Text(line).smallText()
                }
                if stepUp.showCode {
                    Button("Confirm") { Task { await stepUp.confirm(session) } }
                        .buttonStyle(.primary)
                        .disabled(stepUp.busy)
                }
                if stepUp.showApple {
                    Button("Confirm with Apple") { Task { await stepUp.confirmWithApple(session) } }
                        .buttonStyle(.primary)
                        .disabled(stepUp.busy)
                }
                Button("Not now") { stepUp.finish(false) }
                    .buttonStyle(.textLink)
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.ground.ignoresSafeArea())
        .presentationDetents([.medium, .large])
    }
}
