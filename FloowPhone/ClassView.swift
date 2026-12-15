import FloowKit
import SwiftUI

struct ClassView: View {
    let id: String
    @Environment(Session.self) private var session
    @State private var detail: ClassDetail?
    @State private var saved = false
    @State private var saving = false
    @State private var loadError: String?
    @State private var saveError: String?
    @State private var message = MessageModel()
    @State private var writing = false

    var body: some View {
        ScrollViewReader { proxy in
            page(proxy)
        }
        .screen(detail?.title ?? "Class")
        .refreshable { await load() }
        .task { await load() }
    }

    private func page(_ proxy: ScrollViewProxy) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Thumb()
                if let detail {
                    if let type = detail.type.label {
                        Text(type).labelText()
                    }
                    Text(detail.title).pageTitle()
                    facts(detail)
                    if let description = detail.description {
                        Text(description).voiceText()
                    }
                    Button { Task { await toggleSave() } } label: {
                        HStack(spacing: 8) {
                            Image(systemName: saved ? "bookmark.fill" : "bookmark").accessibilityHidden(true)
                            Text(saved ? "Saved" : "Save")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.secondary)
                    .disabled(saving)
                    .accessibilityAddTraits(saved ? .isSelected : [])
                }
                if let line = saveError ?? loadError {
                    Text(line).smallText()
                }
                if detail != nil {
                    if message.sent {
                        Text("Thanks for writing. A person will reply within one working day.").bodyText()
                    } else {
                        Button("Message Florence about this class") { writing.toggle() }
                            .buttonStyle(.textLink)
                            .accessibilityValue(expanded)
                        if writing {
                            MessageField(label: "Your message", model: message, proxy: proxy)
                            Button("Send message") {
                                Task { await message.send(session, classId: id, MessageModel.classLines) }
                            }
                            .buttonStyle(.primary)
                            .disabled(message.busy)
                            .id(MessageField.send)
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("class-page")
    }

    private var expanded: String {
        writing ? "Expanded" : "Collapsed"
    }

    private struct Fact: Hashable {
        let name: String
        let value: String?
    }

    private func facts(_ detail: ClassDetail) -> some View {
        let rows = [Fact(name: "Length", value: Format.minutes(detail.durationS)),
                    Fact(name: "Body area", value: detail.bodyArea),
                    Fact(name: "Equipment", value: Format.kit(detail.kit))].filter { $0.value != nil }
        return Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
            ForEach(rows, id: \.name) { row in
                GridRow {
                    Text(row.name).smallText()
                    Text(row.value ?? "").bodyText()
                }
            }
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Hairline() }
        .overlay(alignment: .bottom) { Hairline() }
    }

    private func load() async {
        do {
            async let detail = session.api.classDetail(id: id)
            async let practice = session.api.practice()
            let (loaded, mine) = try await (detail, practice)
            self.detail = loaded
            saved = mine.saved.contains(id)
            loadError = nil
        } catch {
            loadError = session.line(for: error, ["class_unknown": "This class is no longer in the library."],
                                     otherwise: "This class could not load. Check your connection and pull down to try again.")
        }
    }

    private func toggleSave() async {
        let wasSaved = saved
        saveError = nil
        saving = true
        defer { saving = false }
        do {
            if wasSaved {
                saved = try await session.api.unsave(classId: id).saved
            } else {
                saved = try await session.api.save(classId: id).saved
            }
        } catch {
            saveError = session.line(
                for: error, ["demo_account": "This is the demo account, so it cannot save classes."],
                otherwise: wasSaved ? "This class could not be removed from your saved classes. Try again."
                    : "This class could not be saved. Try again.")
        }
    }
}
