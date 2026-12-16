import FloowKit
import Observation
import SwiftUI

@MainActor @Observable
final class PracticeModel {
    var saved: [ClassRow] = []
    var history: [ClassRow] = []
    var loaded = false
    var failed: String?

    func load(_ session: Session) async {
        do {
            async let practice = session.api.practice()
            async let library = session.api.classes()
            let (mine, all) = try await (practice, library)
            let byId = Dictionary(all.classes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            // Left part way, as the website has it. An older API sends no finished flag: not known, so no mark.
            let unfinished = Set(mine.progress.filter { $0.finished == false && $0.positionMs >= 1000 }.map(\.classId))
            saved = mine.saved.compactMap { id in
                byId[id].map { ClassRow(before: unfinished.contains(id) ? "Continue" : nil, item: $0) }
            }
            // Continue sits on a class's newest play only
            var marked: Set<String> = []
            // A class taken out of the library drops out of the history list too
            history = mine.history
                .sorted { $0.startedAt > $1.startedAt }
                .compactMap { played in
                    byId[played.classId].map { item in
                        let mark = unfinished.contains(item.id) && marked.insert(item.id).inserted
                        return ClassRow(before: Format.date(played.startedAt) + (mark ? " · Continue" : ""), item: item)
                    }
                }
            failed = nil
        } catch {
            // The page was left: nothing failed
            if Task.isCancelled { return }
            show(session.line(for: error, otherwise: "Your practice could not load. Check your connection and try again."), in: &failed)
        }
        loaded = true
    }

    func retry(_ session: Session) async {
        failed = nil
        loaded = false
        await load(session)
    }
}

struct PracticeView: View {
    @Environment(Session.self) private var session
    @State private var model = PracticeModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                Text("Your practice").pageTitle()
                if let failed = model.failed {
                    ErrorBox(line: failed) { Task { await model.retry(session) } }
                } else {
                    section("Saved", model.saved, none: "No saved classes. Save a class from its page.")
                    section("History", model.history, none: "No classes played yet.")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .screen("Your practice")
        .refreshable { await model.load(session) }
        .task { await model.load(session) }
    }

    private func section(_ title: String, _ rows: [ClassRow], none: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).sectionTitle()
            if !model.loaded {
                Loading {
                    HStack(spacing: 16) {
                        Bone(picture: true).frame(width: 128)
                        VStack(alignment: .leading, spacing: 8) {
                            Bone(height: 20)
                            Bone(width: 120)
                        }
                    }
                    .padding(.vertical, 16)
                }
            } else if rows.isEmpty {
                Text(none).bodyText()
            } else {
                Rows(rows: rows)
            }
        }
    }
}

struct ClassRow {
    let before: String?
    let item: ClassSummary
}

/// Class rows: picture, name and info, and a chevron.
private struct Rows: View {
    let rows: [ClassRow]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                NavigationLink(value: ClassRoute(id: row.item.id)) {
                    HStack(spacing: 16) {
                        Thumb(url: row.item.thumbURL).frame(width: 128)
                        VStack(alignment: .leading, spacing: 8) {
                            if let before = row.before {
                                Text(before).labelText()
                            }
                            Text(row.item.title).cardName().lineLimit(2)
                            Text(Format.meta(row.item)).smallText()
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(Typeface.label)
                            .foregroundStyle(Palette.ink)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 16)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("class.\(row.item.id)")
                .overlay(alignment: .top) { Hairline() }
            }
        }
        .overlay(alignment: .bottom) {
            if !rows.isEmpty { Hairline() }
        }
    }
}
