import FloowKit
import Observation
import SwiftUI
import UIKit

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
        /// What VoiceOver hears once it has gone
        let sent: String
    }

    static let classLines = Wording(own: Lines.with([
        "body_invalid": "Write a message of up to 5,000 characters.",
        "email_unverified": "Messages need a confirmed email address on your account, so we can reply.",
        "rate_limited": "Too many messages sent. Try again later.",
        "demo_account": "This is the demo account, so it cannot send notes.",
    ]), otherwise: "Your message could not be sent. Please try again.",
        sent: "Thanks for writing. A person will reply within one working day.")

    static let noteLines = Wording(own: Lines.account.merging([
        "body_invalid": "Write a note of up to 5,000 characters.",
        "rate_limited": "Too many notes sent. Try again later.",
        "demo_account": "This is the demo account, so it cannot send notes.",
    ]) { $1 }, otherwise: Lines.generic, sent: "Thank you, we have your note.")

    /// `classId` nil sends a note to us.
    func send(_ session: Session, classId: String?, _ lines: Wording) async {
        errorLine = nil
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, body.utf16.count <= 5000 else {
            show(lines.own["body_invalid"], in: &errorLine)
            return
        }
        busy = true
        defer { busy = false }
        do {
            _ = try await session.api.sendMessage(MessageRequest(kind: classId == nil ? .general : .class, classId: classId, body: body))
            text = ""
            sent = true
            announce(lines.sent)
        } catch {
            show(session.line(for: error, lines.own, otherwise: lines.otherwise), in: &errorLine)
        }
    }
}

/// The text box, its label above it and its error line below. When the box gets focus it scrolls the view marked
/// `.messageSend()`, the Send button, above the keyboard.
struct MessageField: View {
    static let send = "message-send"

    let label: String
    @Bindable var model: MessageModel
    let proxy: ScrollViewProxy
    @FocusState private var focused: Bool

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
                .overlay(Rectangle().stroke(Palette.fieldEdge, lineWidth: 1))
                .accessibilityLabel(label)
                .focused($focused)
                .task(id: focused) {
                    // Wait for the keyboard to finish rising, so the button lands above it
                    guard focused, (try? await Task.sleep(for: .milliseconds(400))) != nil else { return }
                    withAnimation { proxy.scrollTo(Self.send, anchor: .bottom) }
                }
                // Again once the keyboard is fully up: on a slow phone it is still rising after the wait above
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    if focused { withAnimation { proxy.scrollTo(Self.send, anchor: .bottom) } }
                }
            if let line = model.errorLine {
                Text(line).smallText()
            }
        }
    }
}

extension View {
    /// Marks the Send button for `MessageField`: a real 16pt space under it is what the scroll brings to the
    /// keyboard's top edge, predictive bar included, so the button sits 16pt above it and the page can always scroll
    /// that far.
    func messageSend() -> some View {
        VStack(alignment: .leading, spacing: 0) {
            self
            Color.clear.frame(height: 16).id(MessageField.send)
        }
    }
}
