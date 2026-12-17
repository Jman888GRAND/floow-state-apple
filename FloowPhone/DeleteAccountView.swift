import FloowKit
import Observation
import SwiftUI

@MainActor @Observable
final class DeleteAccountModel {
    var errorLine: String?
    var busy = false
    /// The paid time left and what the API offers instead, or a line saying it could not load
    private(set) var previewLines: [String] = []
    /// Only once the paid time has been shown: the member decides knowing what deleting ends
    private(set) var canDelete = false
    /// The paid time could not be checked
    private(set) var previewFailed = false

    /// The API's delete screen data: changes nothing and needs no step-up.
    func preview(_ session: Session) async {
        do {
            if case .cancelInstead(let offer?) = try await session.api.deleteAccount(DeleteAccountRequest()) {
                // The API's line points at a cancel this app has nowhere to offer, so the sentence says what it means
                let until = Format.shortDate(offer.until)
                previewLines = ["Your membership is paid until \(until).",
                                "If you cancel instead, you keep watching until \(until) and your class history is kept."]
            } else {
                previewLines = []
            }
        } catch let error as APIError where error.code == "demo_account" {
            // The API refuses the demo account every delete call: there is no paid time to show
            previewLines = []
        } catch {
            // The page was left: nothing failed
            if Task.isCancelled { return }
            let line = "We could not check whether you have paid time left."
            announce(line)
            previewLines = [line]
            previewFailed = true
            canDelete = false
            return
        }
        previewFailed = false
        canDelete = true
    }

    /// Paid time left, a trial that is paid for once it ends, or a pause that charges again when it resumes
    func stopsPayments(_ me: Me) -> Bool {
        if !previewFailed && !previewLines.isEmpty { return true }
        return me.subscription.map { [.trialing, .paused].contains($0.status) } ?? false
    }

    func delete(_ session: Session, me: Me) async {
        errorLine = nil
        busy = true
        defer { busy = false }
        do {
            let result = try await session.stepUp.guarded(session, me: me) {
                try await session.api.deleteAccount(DeleteAccountRequest(confirm: true))
            }
            if result == .deleting { session.accountDeleted(emailed: me.email != nil && me.emailVerified) }
        } catch {
            show(session.line(for: error, Lines.account, otherwise: Lines.generic), in: &errorLine)
        }
    }
}

struct DeleteAccountView: View {
    let me: Me
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var model = DeleteAccountModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Delete account").pageTitle()
                if model.previewFailed {
                    ErrorBox(line: model.previewLines.first ?? "") { Task { await model.preview(session) } }
                } else {
                    // Plain text only: the alternative has no button or link
                    ForEach(model.previewLines, id: \.self) { line in
                        Text(line).bodyText()
                    }
                }
                Choice(title: "Delete") {
                    Text("Deleting ends your access at once and deletes your account and class history. It cannot be undone.")
                        .bodyText()
                    if model.stopsPayments(me) {
                        Text("Deleting also stops your payments.").bodyText()
                    }
                    Button("Delete my account") { Task { await model.delete(session, me: me) } }
                        .buttonStyle(.secondary)
                        .disabled(model.busy || !model.canDelete)
                }
                if let line = model.errorLine {
                    Text(line).smallText()
                }
                Button("Keep my account") { dismiss() }
                    .buttonStyle(.textLink)
            }
            .padding(.horizontal, 16)
            .padding(.top, 32)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .screen("Delete account")
        .task { await model.preview(session) }
    }
}

private struct Choice<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).sectionTitle()
            content
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(Rectangle().stroke(Palette.lineStrong, lineWidth: 1))
    }
}

struct DeletedView: View {
    @Environment(Session.self) private var session

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Your account is being deleted").pageTitle()
            Text(session.deletedLine).bodyText()
            Button("Sign in") { session.deleted = false }
                .buttonStyle(.textLink)
        }
        .padding(.horizontal, 16)
        .padding(.top, 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.ground.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) {
            Wordmark()
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(Palette.ground)
        }
    }
}
