import FloowKit
import Foundation
import Observation

enum Place: Hashable {
    case today, classes, practice, account
}

struct ClassRoute: Hashable {
    let id: String
}

/// The signed-in member's session: the API, where the token is kept, and which place the app shows.
@MainActor @Observable
final class Session {
    let api: APIClient
    let tokens: any TokenStore
    let apple: AppleAuthorizer
    let stepUp: StepUp
    /// Chromecast, when the build has our receiver's app ID
    let cast: (any CastLink)?
    var signedIn: Bool
    var place = Place.today
    /// The account was just deleted: the app says so instead of showing sign-in.
    var deleted = false

    init(tokens: any TokenStore, urlSession: URLSession = .shared, cast: (any CastLink)? = nil) {
        self.tokens = tokens
        api = APIClient(client: .ios, tokens: tokens, session: urlSession)
        apple = AppleAuthorizer()
        stepUp = StepUp()
        self.cast = cast
        signedIn = tokens.read() != nil
    }

    static func live() -> Session {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if let scenario = environment["FLOOW_FIXTURES"].flatMap(FixtureAPI.Scenario.init(rawValue:)) {
            let session = fixture(scenario, cast: FixtureCast(plays: true))
            // Paths that fail as if the phone had no connection, comma separated
            environment["FLOOW_OFFLINE"]?.split(separator: ",").forEach { FixtureAPI.offline(String($0)) }
            return session
        }
        #endif
        let appID = Bundle.main.object(forInfoDictionaryKey: "FloowCastAppID") as? String ?? ""
        return Session(tokens: KeychainTokenStore(), cast: GoogleCast.make(appID: appID))
    }

    func didSignIn() {
        place = .today
        deleted = false
        signedIn = true
    }

    func signedOut() {
        tokens.delete()
        signedIn = false
    }

    func accountDeleted() {
        tokens.delete()
        deleted = true
        signedIn = false
    }

    /// The line to show when a call fails: the screen's own line for the API's error code, the maintenance line
    /// while a restore runs, otherwise `otherwise`. After a 401 the app is signed in only while a token is stored: the
    /// API client forgets a revoked token only if it is still the one the call sent, so a newer sign-in stays.
    func line(for error: any Error, _ own: [String: String] = [:], otherwise: String) -> String {
        guard let error = error as? APIError else { return otherwise }
        if error.status == 401 { signedIn = tokens.read() != nil }
        guard let code = error.code else { return otherwise }
        if let line = own[code] { return line }
        return code == "maintenance" ? "floow state is down for maintenance. Try again later." : otherwise
    }
}

enum Lines {
    static let generic = "Something went wrong. Please try again."

    /// The lines every screen shares. A screen merges its own few on top with `with`.
    static let shared: [String: String] = [
        "rate_limited": "Too many codes requested. Try again later.",
        "code_invalid": "That code is not right or has expired. Check the latest email, or send a new code.",
        "too_many_tries": "Too many wrong codes. Send a new code and try again.",
        "class_unknown": "This class is no longer in the library.",
        "demo_account": "This is the demo account, so it cannot be changed.",
    ]

    static func with(_ own: [String: String]) -> [String: String] {
        shared.merging(own) { $1 }
    }

    static let account = with([
        "step_up_required": "Confirm it is you, then try again.",
        "email_unverified": "This needs a confirmed email address on your account. Add one under Email.",
        "device_unknown": "That device is already signed out.",
        "not_configured": "This is not available right now. Please try again later.",
    ])
}
