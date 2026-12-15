import SwiftUI

@main
struct FloowPhoneApp: App {
    @State private var session = Session.live()

    init() {
        Typeface.register()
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
                .tabItem { Text("Today") }
                .tag(Place.today)
            NavigationStack { ClassesView().classDestination() }
                .tabItem { Text("Classes") }
                .tag(Place.classes)
            NavigationStack { PracticeView().classDestination() }
                .tabItem { Text("Your practice") }
                .tag(Place.practice)
            NavigationStack { AccountView() }
                .tabItem { Text("Account") }
                .tag(Place.account)
        }
        .sheet(isPresented: $stepUp.shown, onDismiss: { stepUp.finish(false) }) {
            StepUpView()
        }
    }
}

extension View {
    func classDestination() -> some View {
        navigationDestination(for: ClassRoute.self) { ClassView(id: $0.id) }
    }
}
