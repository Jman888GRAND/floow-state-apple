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
    }

    static let classLines = Wording(own: Lines.with([
        "body_invalid": "Write a message of up to 5,000 characters.",
        "email_unverified": "Messages need a confirmed email address on your account, so we can reply.",
        "rate_limited": "Too many messages sent. Try again later.",
        "demo_account": "This is the demo account, so it cannot send notes.",
    ]), otherwise: "Your message could not be sent. Please try again.")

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
                .overlay(Rectangle().stroke(Palette.lineStrong, lineWidth: 1))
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
    /// Marks the Send button for `MessageField`. The mark reaches 16pt below the button without moving anything, so
    /// the scroll leaves the button 16pt above the keyboard.
    func messageSend() -> some View {
        padding(.bottom, 16).id(MessageField.send).padding(.bottom, -16)
    }
}
