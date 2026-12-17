import AVFoundation
import Combine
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
    /// The class this sign-in put on a Chromecast. Each sign-in starts it afresh; leaving ends it without touching the TV.
    private(set) var tv: CastSession?
    @ObservationIgnored private var signIns = 0
    @ObservationIgnored private var revokedWatch: AnyCancellable?
    var place = Place.today
    /// The account was just deleted: the app says so instead of showing sign-in.
    var deleted = false
    /// What the deleted screen says: the email comes only to an address confirmed when the deletion started
    private(set) var deletedLine = ""
    /// The stream for a play grant: Mux's, signed by the grant's token. Neither the URL nor the item is ever logged.
    @ObservationIgnored var stream: @MainActor (PlayGrant) -> AVPlayerItem = { grant in
        AVPlayerItem(url: StreamURL.of(playbackId: grant.playbackId, token: grant.playbackToken))
    }

    init(tokens: any TokenStore, urlSession: URLSession = .shared, cast: (any CastLink)? = nil) {
        self.tokens = tokens
        api = APIClient(client: .ios, tokens: tokens, session: urlSession)
        apple = AppleAuthorizer()
        stepUp = StepUp()
        self.cast = cast
        signedIn = tokens.read() != nil
        if signedIn { startTv() }
        // Calls that ignore their errors, such as events and Today's saved place, still sign a revoked session out
        revokedWatch = NotificationCenter.default.publisher(for: APIClient.sessionRevoked, object: api)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.checkToken() }
    }

    static func live() -> Session {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if let scenario = environment["FLOOW_FIXTURES"].flatMap(FixtureAPI.Scenario.init(rawValue:)) {
            let cast = FixtureCast(plays: true)
            // A TV this phone joined before, playing another phone's class
            if let name = environment["FLOOW_TV"] { cast.resume(name, playing: "play.someone-else") }
            // Paths that go offline once a class goes to the TV
            if let paths = environment["FLOOW_OFFLINE_ON_TV"] {
                cast.onLoad = { for path in paths.split(separator: ",") { FixtureAPI.offline(String(path)) } }
            }
            let session = fixture(scenario, cast: cast)
            if let address = environment["FLOOW_EMAIL"] { FixtureAPI.email(address) }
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
        startTv()
    }

    func signedOut() {
        tokens.delete()
        signedIn = false
        endTv()
    }

    func accountDeleted(emailed: Bool) {
        tokens.delete()
        deletedLine = emailed ? "You are signed out. We will email you when it is done." : "You are signed out."
        deleted = true
        signedIn = false
        endTv()
    }

    private func startTv() {
        tv?.end()
        signIns += 1
        tv = CastSession(generation: signIns, link: cast)
    }

    private func endTv() {
        tv?.end()
        tv = nil
    }

    /// Signed in only while a token is stored: the API client forgets a revoked token only if it is still the one the
    /// call sent, so a newer sign-in stays.
    private func checkToken() {
        signedIn = tokens.read() != nil
        if !signedIn { endTv() }
    }

    /// The line to show when a call fails: the screen's own line for the API's error code, the maintenance line
    /// while a restore runs, otherwise `otherwise`. After a 401 the app is signed in only while a token is stored: the
    /// API client forgets a revoked token only if it is still the one the call sent, so a newer sign-in stays.
    func line(for error: any Error, _ own: [String: String] = [:], otherwise: String) -> String {
        guard let error = error as? APIError else { return otherwise }
        if error.status == 401 { checkToken() }
        guard let code = error.code else { return otherwise }
        if let line = own[code] { return line }
        return code == "maintenance" ? "floow state is down for maintenance. Try again later." : otherwise
    }
}

/// The signed stream for a play grant, built as the website's Cast receiver builds it: the token only in the query.
enum StreamURL {
    private static let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    static func of(playbackId: String, token: String) -> URL {
        let id = playbackId.addingPercentEncoding(withAllowedCharacters: plain) ?? ""
        let signed = token.addingPercentEncoding(withAllowedCharacters: plain) ?? ""
        // Every character outside the unreserved set is encoded, so the string is always a valid URL
        return URL(string: "https://stream.mux.com/\(id).m3u8?token=\(signed)")!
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
        "email_unverified": "This needs a confirmed email address on your account.",
        "device_unknown": "That device is already signed out.",
        "not_configured": "This is not available right now. Please try again later.",
    ])
}
