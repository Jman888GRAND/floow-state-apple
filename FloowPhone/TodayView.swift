import FloowKit
import SwiftUI

struct TodayView: View {
    @Environment(Session.self) private var session
    @State private var state = Shown.loading

    enum Shown {
        case loading, notActive, notMember, noClass
        case ready(ClassSummary)
        case failed(String)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch state {
                case .loading:
                    EmptyView()
                case .notActive:
                    Text("Your membership is not active.").bodyText()
                    Button("Go to your account") { session.place = .account }
                        .buttonStyle(.primary)
                case .notMember:
                    Text("You are not a member yet.").bodyText()
                case .noClass:
                    Text("No class for today yet.").bodyText()
                    browse
                case .ready(let item):
                    NavigationLink(value: ClassRoute(id: item.id)) { Thumb() }
                        .buttonStyle(.plain)
                        .accessibilityHidden(true)
                    Text(item.title).pageTitle()
                    Text(Format.meta(item)).smallText()
                    NavigationLink(value: ClassRoute(id: item.id)) {
                        HStack(spacing: 8) {
                            Image(systemName: "play.fill").accessibilityHidden(true)
                            Text("Play")
                        }
                    }
                    .buttonStyle(.primary)
                    .accessibilityLabel("Play \(item.title)")
                    browse
                case .failed(let line):
                    Text(line).bodyText()
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("today")
        .screen("Today")
        .refreshable { await load() }
        .task { await load() }
    }

    private var browse: some View {
        Button("Browse all classes") { session.place = .classes }
            .buttonStyle(.textLink)
    }

    private func load() async {
        do {
            let me = try await session.api.me()
            guard me.access else {
                state = me.subscription == nil ? .notMember : .notActive
                return
            }
            state = try await session.api.today().class.map(Shown.ready) ?? .noClass
        } catch {
            state = .failed(session.line(for: error, otherwise: "Today could not load. Check your connection and pull down to try again."))
        }
    }
}
