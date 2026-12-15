import FloowKit
import Observation
import SwiftUI

@MainActor @Observable
final class DeleteAccountModel {
    var cancelInstead: CancelInstead?
    var errorLine: String?
    var busy = false

    /// Asks without confirming: the API answers with the cancel-instead offer while paid time is left.
    func load(_ session: Session) async {
        errorLine = nil
        do {
            if case .cancelInstead(let offer) = try await session.api.deleteAccount(DeleteAccountRequest()) {
                cancelInstead = offer
            }
        } catch {
            errorLine = session.line(for: error, Lines.account, otherwise: Lines.generic)
        }
    }

    func delete(_ session: Session, me: Me) async {
        errorLine = nil
        busy = true
        defer { busy = false }
        do {
            let result = try await session.stepUp.guarded(session, me: me) {
                try await session.api.deleteAccount(DeleteAccountRequest(confirm: true))
            }
            if result == .deleting { session.accountDeleted() }
        } catch {
            errorLine = session.line(for: error, Lines.account, otherwise: Lines.generic)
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
                if let offer = model.cancelInstead {
                    Choice(title: "Cancel instead") {
                        Text("Nothing more is charged, and your class history is kept.").bodyText()
                        Text(offer.line).bodyText()
                    }
                }
                Choice(title: "Delete") {
                    Text("Deleting ends your access at once and deletes your account and class history. It cannot be undone.")
                        .bodyText()
                    Button("Delete my account") { Task { await model.delete(session, me: me) } }
                        .buttonStyle(.secondary)
                        .disabled(model.busy)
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
        .task { await model.load(session) }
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
            Text("You are signed out. We will email you when it is done.").bodyText()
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
