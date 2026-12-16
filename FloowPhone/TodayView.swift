import FloowKit
import Observation
import SwiftUI

@MainActor @Observable
final class TodayModel {
    enum Shown: Equatable {
        case loading, notActive, noClass
        case notMember(Me)
        case ready(ClassSummary)
        case failed(String)
    }

    var state = Shown.loading

    func load(_ session: Session) async {
        do {
            let me = try await session.api.me()
            guard me.access else {
                state = me.subscription == nil ? .notMember(me) : .notActive
                return
            }
            state = try await session.api.today().class.map(Shown.ready) ?? .noClass
        } catch {
            // The page was left: nothing failed
            if Task.isCancelled { return }
            let line = session.line(for: error, otherwise: "Today could not load. Check your connection and try again.")
            if state != .failed(line) { announce(line) }
            state = .failed(line)
        }
    }

    func retry(_ session: Session) async {
        state = .loading
        await load(session)
    }
}

struct TodayView: View {
    @Environment(Session.self) private var session
    @State private var model = TodayModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch model.state {
                case .loading:
                    Loading {
                        Bone(picture: true)
                        Bone(height: 32)
                        Bone(width: 200)
                        Bone(width: 120, height: 48)
                    }
                case .notActive:
                    Text("Your membership is not active.").bodyText()
                    Button("Go to your account") { session.place = .account }
                        .buttonStyle(.primary)
                case .notMember(let me):
                    Text("You are not a member yet.").bodyText()
                    SignedInAs(me: me)
                case .noClass:
                    Text("No class for today yet.").bodyText()
                    browse
                case .ready(let item):
                    NavigationLink(value: ClassRoute(id: item.id)) { Thumb(url: item.thumbURL) }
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
                    ErrorBox(line: line) { Task { await model.retry(session) } }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("today")
        .screen("Today")
        .refreshable { await model.load(session) }
        .task { await model.load(session) }
    }

    private var browse: some View {
        Button("Browse all classes") { session.place = .classes }
            .buttonStyle(.textLink)
    }
}
