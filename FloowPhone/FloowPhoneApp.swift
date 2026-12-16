import SwiftUI
import UIKit

@main
struct FloowPhoneApp: App {
    @State private var session = Session.live()

    init() {
        Typeface.register()
        // Ink for every tab, chosen or not: the chosen one shows by its filled symbol
        UITabBar.appearance().unselectedItemTintColor = UIColor(Palette.ink)
        #if DEBUG
        // The UI tests' stand-in API, set up by Session.live: also several offline paths, and slow ones
        let environment = ProcessInfo.processInfo.environment
        for path in environment["FLOOW_OFFLINE"]?.split(separator: ",") ?? [] { FixtureAPI.offline(String(path)) }
        for path in environment["FLOOW_SLOW"]?.split(separator: ",") ?? [] { FixtureAPI.slow(String(path)) }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                #if DEBUG
                .overlay(alignment: .topLeading) {
                    if ProcessInfo.processInfo.environment["FLOOW_FIXTURES"] != nil { KeyboardProbe() }
                }
                #endif
        }
    }
}

struct RootView: View {
    @Environment(Session.self) private var session

    var body: some View {
        Group {
            if session.deleted {
                DeletedView()
            } else if session.signedIn {
                MainView()
            } else {
                SignInView()
            }
        }
        .tint(Palette.ink)
        .preferredColorScheme(.light)
    }
}

/// Four places, as on the website: Today comes first.
struct MainView: View {
    @Environment(Session.self) private var session

    var body: some View {
        @Bindable var session = session
        @Bindable var stepUp = session.stepUp
        TabView(selection: $session.place) {
            NavigationStack { TodayView().classDestination() }
                .tabItem { tab(.today) }
                .tag(Place.today)
            NavigationStack { ClassesView().classDestination() }
                .tabItem { tab(.classes) }
                .tag(Place.classes)
            NavigationStack { PracticeView().classDestination() }
                .tabItem { tab(.practice) }
                .tag(Place.practice)
            NavigationStack { AccountView() }
                .tabItem { tab(.account) }
                .tag(Place.account)
        }
        .sheet(isPresented: $stepUp.shown, onDismiss: { stepUp.finish(false) }) {
            StepUpView()
        }
    }

    private func tab(_ place: Place) -> some View {
        Label {
            Text(place.name)
        } icon: {
            // The tab bar would fill every symbol: outline at rest, filled only when chosen
            Image(systemName: place.symbol(selected: session.place == place))
                .environment(\.symbolVariants, .none)
        }
    }
}

extension Place {
    var name: String {
        switch self {
        case .today: return "Today"
        case .classes: return "Classes"
        case .practice: return "Your practice"
        case .account: return "Account"
        }
    }

    func symbol(selected: Bool) -> String {
        let outline = switch self {
        case .today: "sun.horizon"
        case .classes: "square.grid.2x2"
        case .practice: "bookmark"
        case .account: "person.crop.circle"
        }
        return selected ? outline + ".fill" : outline
    }
}

extension View {
    func classDestination() -> some View {
        navigationDestination(for: ClassRoute.self) { ClassView(id: $0.id) }
    }
}
