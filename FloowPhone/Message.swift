import FloowKit
import Observation
import SwiftUI

/// A message to a person: about a class from its page, or a note to us from Account.
@MainActor @Observable
final class MessageModel {
    var text = ""
    var errorLine: String?
    var sent = false
    var busy = false

    struct Wording {
        let own: [String: String]
        let otherwise: String
    }

    static let classLines = Wording(own: [
        "body_invalid": "Write a message of up to 5,000 characters.",
        "email_unverified": "Confirm your email address first, on your account page.",
        "rate_limited": "Too many messages sent. Try again later.",
        "demo_account": "This is the demo account, so it cannot send notes.",
    ], otherwise: "Your message could not be sent. Please try again.")

    static let noteLines = Wording(own: Lines.account.merging([
        "body_invalid": "Write a note of up to 5,000 characters.",
        "rate_limited": "Too many notes sent. Try again later.",
        "demo_account": "This is the demo account, so it cannot send notes.",
    ]) { $1 }, otherwise: Lines.generic)

    /// `classId` nil sends a note to us.
    func send(_ session: Session, classId: String?, _ lines: Wording) async {
        errorLine = nil
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, body.utf16.count <= 5000 else {
            errorLine = lines.own["body_invalid"]
            return
        }
        busy = true
        defer { busy = false }
        do {
            _ = try await session.api.sendMessage(MessageRequest(kind: classId == nil ? .general : .class, classId: classId, body: body))
            text = ""
            sent = true
        } catch {
            errorLine = session.line(for: error, lines.own, otherwise: lines.otherwise)
        }
    }
}

/// The text box, its label above it and its error line below.
struct MessageField: View {
    let label: String
    @Bindable var model: MessageModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).fieldLabel()
            TextEditor(text: $model.text)
                .font(Typeface.body)
                .foregroundStyle(Palette.ink)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .frame(minHeight: 128)
                .background(Palette.field)
                .overlay(Rectangle().stroke(Palette.lineStrong, lineWidth: 1))
                .accessibilityLabel(label)
            if let line = model.errorLine {
                Text(line).smallText()
            }
        }
    }
}
