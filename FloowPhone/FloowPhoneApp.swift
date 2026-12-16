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
    @State private var paths = Paths()

    var body: some View {
        @Bindable var session = session
        @Bindable var stepUp = session.stepUp
        TabView(selection: $session.place) {
            stack(.today) { TodayView() }
            stack(.classes) { ClassesView() }
            stack(.practice) { PracticeView() }
            stack(.account) { AccountView() }
        }
        .sheet(isPresented: $stepUp.shown, onDismiss: { stepUp.finish(false) }) {
            StepUpView()
        }
    }

    /// A place's pages, with the bar for a class on the TV above the tab bar; the bar opens that class's page here.
    private func stack<Root: View>(_ place: Place, @ViewBuilder _ root: () -> Root) -> some View {
        NavigationStack(path: $paths[place]) { root().classDestination() }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let tv = session.tv {
                    CastBar(tv: tv) { paths[place].append(ClassRoute(id: $0)) }
                }
            }
            .tabItem { tab(place) }
            .tag(place)
    }

    private struct Paths {
        private var all: [Place: NavigationPath] = [:]

        subscript(_ place: Place) -> NavigationPath {
            get { all[place] ?? NavigationPath() }
            set { all[place] = newValue }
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
