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
            saved = mine.saved.compactMap { id in byId[id].map { ClassRow(before: nil, item: $0) } }
            // A class taken out of the library drops out of the history list too
            history = mine.history
                .sorted { $0.startedAt > $1.startedAt }
                .compactMap { played in
                    byId[played.classId].map { ClassRow(before: Format.date(played.startedAt), item: $0) }
                }
            failed = nil
        } catch {
            failed = session.line(for: error, otherwise: "Your practice could not load. Check your connection and pull down to try again.")
        }
        loaded = true
    }
}

struct PracticeView: View {
    @Environment(Session.self) private var session
    @State private var model = PracticeModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                Text("Your practice").pageTitle()
                VStack(alignment: .leading, spacing: 16) {
                    Text("Saved").sectionTitle()
                    if model.loaded && model.saved.isEmpty {
                        Text("No saved classes. Save a class from its page.").bodyText()
                    } else {
                        Rows(rows: model.saved)
                    }
                }
                VStack(alignment: .leading, spacing: 16) {
                    Text("History").sectionTitle()
                    if model.loaded && model.history.isEmpty {
                        Text("No classes played yet.").bodyText()
                    } else {
                        Rows(rows: model.history)
                    }
                }
                if let failed = model.failed {
                    Text(failed).bodyText()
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
                        Thumb().frame(width: 128)
                        VStack(alignment: .leading, spacing: 8) {
                            if let before = row.before {
                                Text(before).labelText()
                            }
                            Text(row.item.title).cardName().lineLimit(1)
                            Text(Format.meta(row.item)).smallText()
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13))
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
