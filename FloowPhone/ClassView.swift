import FloowKit
import Observation
import SwiftUI

/// The class page's class, account and saved state.
@MainActor @Observable
final class ClassPageModel {
    let id: String
    var detail: ClassDetail?
    var saved = false
    var saving = false
    var loadError: String?
    var saveError: String?
    /// From the account: only members get Play, and the demo account cannot save
    var me: Me?
    var access: Bool { me?.access ?? false }
    var demo: Bool { me?.isDemo ?? false }

    init(id: String) {
        self.id = id
    }

    func load(_ session: Session, player: PlayerModel?) async {
        do {
            async let detail = session.api.classDetail(id: id)
            async let practice = session.api.practice()
            async let progress = session.api.progress(classId: id)
            async let account = session.api.me()
            let (loaded, mine, place, me) = try await (detail, practice, progress, account)
            self.me = me
            self.detail = loaded
            saved = mine.saved.contains(id)
            player?.title = loaded.title
            player?.restore(place)
            loadError = nil
        } catch {
            // The page was left: nothing failed
            if Task.isCancelled { return }
            show(session.line(for: error, Lines.shared, otherwise: "This class could not load. Check your connection and try again."),
                 in: &loadError)
        }
    }

    func retry(_ session: Session, player: PlayerModel?) async {
        loadError = nil
        await load(session, player: player)
    }

    func toggleSave(_ session: Session) async {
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
            announce(saved ? "This class is saved." : "This class is no longer saved.")
        } catch {
            show(session.line(
                for: error, Lines.with(["demo_account": Self.demoSave]),
                otherwise: wasSaved ? "This class could not be removed from your saved classes. Try again."
                    : "This class could not be saved. Try again."), in: &saveError)
        }
    }

    static let demoSave = "This is the demo account, so it cannot save classes."
}

struct ClassView: View {
    let id: String
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var model: ClassPageModel
    @State private var message = MessageModel()
    @State private var writing = false
    @State private var player: PlayerModel?
    @Environment(\.dynamicTypeSize) private var textSize

    init(id: String) {
        self.id = id
        _model = State(initialValue: ClassPageModel(id: id))
    }

    private var detail: ClassDetail? { model.detail }
    private var saved: Bool { model.saved }
    private var access: Bool { model.access }
    private var demo: Bool { model.demo }

    // A ZStack, not a Group: a Group would hand onDisappear to the page, which goes when the player opens
    var body: some View {
        ZStack {
            switch player?.screen {
            case .room?:
                if let player { PlayerRoom(model: player, canCast: session.cast != nil) }
            case .end?:
                EndScreen(next: player?.next) {
                    player?.done()
                    dismiss()
                }
            default:
                ScrollViewReader { proxy in
                    page(proxy)
                }
                .screen(detail?.title ?? "Class")
                .refreshable { await model.load(session, player: player) }
            }
        }
        // One modifier whose value only changes with the screen: one inside each branch kept the end screen redrawing
        .toolbar((player?.screen ?? .before) == .before ? .automatic : .hidden, for: .navigationBar, .tabBar)
        .task {
            if player == nil { player = PlayerModel(classId: id, session: session) }
            await model.load(session, player: player)
        }
        .onDisappear { player?.close() }
        .onChange(of: phase) { _, now in
            if now == .background { player?.background() }
        }
    }

    private func page(_ proxy: ScrollViewProxy) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let line = model.loadError {
                    ErrorBox(line: line) { Task { await model.retry(session, player: player) } }
                } else if detail == nil {
                    Loading {
                        Bone(picture: true)
                        Bone(height: 32)
                        Bone(height: 72)
                        Bone(height: 48)
                    }
                }
                if let detail {
                    Thumb()
                    if let type = detail.type.label {
                        Text(type).labelText()
                    }
                    Text(detail.title).pageTitle()
                    facts(detail)
                    if let description = detail.description {
                        Text(description).voiceText()
                    }
                    if let player, access {
                        Button { Task { await player.play() } } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "play.fill").accessibilityHidden(true)
                                Text("Play")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.primary)
                        .disabled(player.busy)
                    }
                    // Side by side, or one above the other when large text would squeeze them
                    let buttons = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                    buttons {
                        if let player, access, session.cast != nil {
                            Button { player.playOnTv() } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "tv").accessibilityHidden(true)
                                    Text("Play on TV")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.secondary)
                            .disabled(player.busy)
                        }
                        Button { Task { await model.toggleSave(session) } } label: {
                            HStack(spacing: 8) {
                                Image(systemName: saved ? "bookmark.fill" : "bookmark").accessibilityHidden(true)
                                Text(saved ? "Saved" : "Save")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.secondary)
                        .disabled(model.saving || demo)
                        .accessibilityAddTraits(saved ? .isSelected : [])
                    }
                    if demo {
                        Text(ClassPageModel.demoSave).bodyText()
                    }
                    if !access {
                        Text("Classes play for members.").bodyText()
                        if let me = model.me, me.subscription == nil {
                            SignedInAs(me: me)
                        }
                    } else if let name = player?.tvName {
                        Text("Playing on \(name)").bodyText()
                    } else if let resume = player?.resumeMs, resume >= 1000 {
                        Text("Resume from \(Format.clock(resume))").smallText()
                    }
                }
                if let line = player?.error ?? model.saveError {
                    Text(line).smallText()
                }
                if detail != nil {
                    if message.sent {
                        Text(MessageModel.classLines.sent).bodyText()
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
                            .messageSend()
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

}
