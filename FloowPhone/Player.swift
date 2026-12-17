import AVFoundation
import AVKit
import Combine
import FloowKit
import Foundation
import Observation

/// One class's playback, here or on a TV, as the website's class page has it. Every start reads one
/// resume position, and one playback intent has a token per attempt, so an answer for an attempt since overtaken does
/// nothing.
@MainActor @Observable
final class PlayerModel {
    enum Screen { case before, room, end }
    enum Watching { case none, local, tv }
    typealias Schedule = (Duration, @escaping @MainActor @Sendable () -> Void) -> @MainActor () -> Void

    let classId: String
    var title = ""
    private(set) var screen = Screen.before
    /// Here (also when AirPlay shows this player on a TV) or on a Chromecast
    private(set) var watching = Watching.none
    /// Where Play, here or on a TV, carries on from. Saved progress, playback here, the TV's updates and a stop on the
    /// TV write it; the end of the class resets it.
    private(set) var resumeMs = 0
    /// Where the player goes once its stream is ready
    private(set) var startAt: Int?
    private(set) var busy = false
    private(set) var error: String?
    private(set) var next: ClassSummary?
    let video: AVPlayerViewController

    private let session: Session
    private let now: @MainActor () -> Int
    private let schedule: Schedule
    @ObservationIgnored private var token = 0
    @ObservationIgnored private var choosing: Int?
    /// Counts Cast session changes: a load is only followed while the session it was sent on lasts
    @ObservationIgnored private var castLink = 0
    @ObservationIgnored private var grant: PlayGrant?
    @ObservationIgnored private var reporter: PlayReporter?
    @ObservationIgnored private var restartReporter = false
    @ObservationIgnored private var restored = false
    @ObservationIgnored private var airPlayCounted = false
    /// AirPlay showed the class's player, still muted: it plays only if it still shows there once its stream is ready
    @ObservationIgnored private var airPlayStart = false
    /// A load on the TV is out: nothing plays or reports here meanwhile
    @ObservationIgnored private var castLoading = false
    /// The play ID this page put on the TV
    @ObservationIgnored private var tvPlayId: String?
    @ObservationIgnored private var watchers: Set<AnyCancellable> = []

    init(classId: String, session: Session,
         now: @escaping @MainActor () -> Int = { Int(Date().timeIntervalSince1970 * 1000) },
         schedule: @escaping Schedule = PlayReporter.every) {
        self.classId = classId
        self.session = session
        self.now = now
        self.schedule = schedule
        video = AVPlayerViewController()
        // Picture in picture would play the class on after Close, with nothing reporting it
        video.allowsPictureInPicturePlayback = false
    }

    /// The member's saved place, read once: a finished class starts again.
    func restore(_ progress: FloowKit.Progress) {
        guard !restored else { return }
        restored = true
        if let at = progress.positionMs, !progress.finished { resumeMs = at }
    }

    /// Play reads "Continue" from a saved place, with Start from the beginning beside it
    var canContinue: Bool { ClassProgress.continues(fromMs: resumeMs, finished: false) }

    func playFromStart() async {
        await play(from: 0)
    }

    private func attempt() -> Int {
        token += 1
        return token
    }

    private func live(_ attempt: Int) -> Bool {
        attempt == token
    }

    // MARK: Here

    /// `start` replaces the saved place only once the class can play, so a refusal leaves Continue as it was.
    func play(from start: Int? = nil) async {
        // The class is on a Chromecast: back to that room, not a second copy here
        if watching == .tv {
            screen = .room
            return
        }
        error = nil
        // The stream in hand plays on while its grant has time left; otherwise a new one
        if let grant, grant.expiresAt > now() + 60_000, let item = video.player?.currentItem, item.status != .failed {
            _ = attempt()
            if let start { resumeMs = start }
            // Played here now, whatever an AirPlay start left
            airPlayStart = false
            video.player?.isMuted = false
            watching = .local
            screen = .room
            begin()
            return
        }
        guard !busy else { return }
        let current = attempt()
        busy = true
        defer { busy = false }
        do {
            let granted = try await usableGrant(nil)
            guard live(current) else { return }
            if let start { resumeMs = start }
            load(granted)
            watching = .local
            screen = .room
            begin()
        } catch {
            guard live(current) else { return }
            let said = await line(for: error)
            show(said, in: &self.error)
        }
    }

    /// The grant in hand, unless its playback token runs out within a minute; otherwise a new one.
    private func usableGrant(_ casting: CastTarget?) async throws -> PlayGrant {
        if let grant, grant.expiresAt > now() + 60_000 { return grant }
        return try await session.api.play(classId: classId, PlayRequest(casting: casting))
    }

    /// A new stream for the grant. The same play reports on, numbered above what it sent before.
    private func load(_ granted: PlayGrant) {
        let samePlay = grant?.playId == granted.playId
        grant = granted
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        let player = AVPlayer(playerItem: session.stream(granted))
        video.player = player
        guard let item = player.currentItem else { return }
        watchers = []
        player.publisher(for: \.timeControlStatus).dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.playerStatus($0) }.store(in: &watchers)
        airPlayCounted = false
        externalPlayback(player.isExternalPlaybackActive)
        player.publisher(for: \.isExternalPlaybackActive).dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.externalPlayback($0) }.store(in: &watchers)
        item.publisher(for: \.status).receive(on: DispatchQueue.main)
            .sink { [weak self] in
                if $0 == .readyToPlay { self?.ready() }
                if $0 == .failed { self?.streamFailed(item.error) }
            }.store(in: &watchers)
        NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                Task { await self.ended() }
            }.store(in: &watchers)
        reporter?.stop()
        reporter = makeReporter(granted, firstSeq: samePlay ? now() : 0)
        restartReporter = false
    }

    /// The stream here failed or its token ran out: the clock stops, the place is kept, and Play starts a new stream.
    func streamFailed(_ failure: (any Error)? = nil) {
        // The class is going to the TV: this stream is not needed, and Play checks it before using it again
        guard !castLoading else { return }
        // Mux refused the playback token: the next Play needs a new grant
        if Self.forbidden(failure) { grant = nil }
        guard watching == .local else {
            // Not playing here: dropped, so the next Play starts a new stream
            video.player?.replaceCurrentItem(with: nil)
            return
        }
        pauseHere()
        _ = attempt()
        watching = .none
        startAt = nil
        video.player?.replaceCurrentItem(with: nil)
        screen = .before
        show("This class stopped playing. Press \(canContinue ? "Continue" : "Play") to carry on.", in: &error)
    }

    /// AVPlayer's error for an HLS request refused with HTTP 403, at any depth
    private static func forbidden(_ error: (any Error)?) -> Bool {
        guard let error = error.map({ $0 as NSError }) else { return false }
        if error.domain == "CoreMediaErrorDomain" && error.code == -12660 { return true }
        return forbidden(error.userInfo[NSUnderlyingErrorKey] as? any Error)
    }

    private func makeReporter(_ granted: PlayGrant, firstSeq: Int) -> PlayReporter {
        let api = session.api
        return PlayReporter(firstSeq: firstSeq, position: { [weak self] in self?.localMs ?? 0 },
                            send: { _ = try await api.reportPlay(playId: granted.playId, credential: granted.reportCredential, $0) },
                            now: now, schedule: schedule)
    }

    /// Plays from the resume position, once the stream is ready.
    private func begin() {
        guard let player = video.player else { return }
        guard player.currentItem?.status == .readyToPlay else {
            startAt = resumeMs
            return
        }
        startAt = nil
        start(player, at: resumeMs)
    }

    /// The stream is ready to play
    func ready() {
        guard let at = startAt, watching == .local, let player = video.player else { return }
        startAt = nil
        start(player, at: at)
    }

    private func start(_ player: AVPlayer, at ms: Int) {
        if airPlayStart {
            airPlayStart = false
            // The TV went while the stream got ready: nothing plays here
            guard AirPlay.link.showing(player) else {
                _ = attempt()
                watching = .none
                screen = .before
                discard()
                return
            }
            player.isMuted = false
        }
        seek(player, to: ms)
        player.play()
    }

    private func seek(_ player: AVPlayer, to ms: Int) {
        if abs(localMs - ms) >= 1000 {
            player.seek(to: CMTime(value: CMTimeValue(ms), timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    private var localMs: Int {
        if let startAt { return startAt }
        let seconds = video.player?.currentTime().seconds ?? 0
        return seconds.isFinite ? Int((seconds * 1000).rounded()) : 0
    }

    /// The player's own events drive the reporter. It starts again only from a playing event while the class is
    /// meant to play here.
    func playerStatus(_ status: AVPlayer.TimeControlStatus) {
        switch status {
        case .playing:
            // The lock screen, Control Centre or headphones can play the player while the class is not meant to play
            // here: it pauses again
            guard watching == .local, screen == .room, !castLoading, let grant else {
                video.player?.pause()
                return
            }
            if reporter == nil && restartReporter {
                // Numbered from the clock, above anything the TV's receiver sent for this play
                reporter = makeReporter(grant, firstSeq: now())
                restartReporter = false
            }
            reporter?.playing()
        case .waitingToPlayAtSpecifiedRate:
            reporter?.waiting()
        case .paused:
            reporter?.paused()
        @unknown default:
            break
        }
    }

    /// AirPlay shows this player on a TV: cast_start once per connection, as the website counts it.
    func externalPlayback(_ active: Bool) {
        guard active else {
            airPlayCounted = false
            return
        }
        guard !airPlayCounted else { return }
        airPlayCounted = true
        castStart(.airplay)
    }

    private func castStart(_ target: CastTarget) {
        let api = session.api, props = CastStartProps(classId: classId, target: target)
        Task { try? await api.send(.castStart(props)) }
    }

    func ended() async {
        guard watching == .local else { return }
        reporter?.ended()
        reporter = nil
        await finish()
    }

    func background() {
        reporter?.enteredBackground()
    }

    /// The one way from the player back to the class page. Nothing pending carries on and the player here pauses; a
    /// class on a Chromecast carries on there.
    func close() {
        _ = attempt()
        choosing = nil
        // The time played here is reported and the reporter stops; Play here starts a new one from a playing event
        if watching == .local {
            pauseHere()
            watching = .none
        }
        video.player?.pause()
        // Only real changes: a write, even of the same value, redraws the page, and leaving the page also closes
        if error != nil { error = nil }
        if screen != .before { screen = .before }
    }

    /// The quiet end screen. Nothing plays on: the next play is a new grant.
    private func finish() async {
        _ = attempt()
        watching = .none
        resumeMs = 0
        startAt = nil
        grant = nil
        video.player?.replaceCurrentItem(with: nil)
        next = nil
        screen = .end
        // The end screen stands without the next class if it cannot load
        if let today = try? await session.api.today().class, today.id != classId { next = today }
    }

    func done() {
        screen = .before
        session.place = .today
    }

    // MARK: On a Chromecast

    /// The picker opens first; the class is granted and loaded only once a TV connects. A TV already connected gets
    /// the class straight away, so Google's dialog, with its controls for whatever the TV plays, never opens for it.
    func playOnTv() {
        guard let tv = session.tv, let cast = session.cast, !busy else { return }
        error = nil
        tv.follow(self)
        if watching == .tv {
            screen = .room
            return
        }
        let current = attempt()
        if cast.device != nil {
            Task { await castClass(current, tv.generation) }
            return
        }
        choosing = current
        cast.choose()
    }

    /// The page for the class on the TV follows it, however the member got here: the bar, or the page left and
    /// opened again.
    func follow() {
        guard watching == .none, let tv = session.tv, tv.classId == classId, let playId = tv.playId else { return }
        tv.follow(self)
        watching = .tv
        tvPlayId = playId
    }

    /// What the TV says, passed on by the sign-in's TV state, which acts on the TV itself
    func castEvent(_ event: CastEvent) {
        switch event {
        case .connected:
            castLink += 1
            guard let chosen = choosing, live(chosen), let tv = session.tv else { return }
            choosing = nil
            Task { await castClass(chosen, tv.generation) }
        case .disconnected:
            castLink += 1
            choosing = nil
            _ = attempt()
            endTv()
        case .position(let ms):
            if watching == .tv, onTv { resumeMs = ms }
        case .playing:
            break
        case .finished:
            guard watching == .tv, onTv else { return }
            endTv(finished: true)
        case .stopped(let failed):
            guard watching == .tv else { return }
            keepTvPlace()
            endTv()
            if failed { show("The TV stopped playing the class because of an error. Try again.", in: &error) }
        case .replaced:
            guard watching == .tv else { return }
            endTv()
            show("The TV is playing something else.", in: &error)
        case .released:
            castLink += 1
            choosing = nil
            // Where the class had got to, before the next page's load replaces it on the TV
            keepTvPlace()
            endTv()
        }
    }

    /// `generation` is the sign-in the class goes to the TV for: an answer arriving after it ended does nothing.
    private func castClass(_ attempt: Int, _ generation: Int) async {
        guard let cast = session.cast else { return }
        let link = castLink
        busy = true
        defer { busy = false }
        do {
            let granted = try await usableGrant(.chromecast)
            guard live(attempt), link == castLink, signedIn(generation) else { return }
            pauseHere()
            castLoading = true
            defer { castLoading = false }
            let from = resumeMs
            try await cast.load(CastLoad(
                contentID: granted.playId, title: title, startMs: from, autoplay: true,
                customData: ["play_id": granted.playId, "report_credential": granted.reportCredential,
                             "playback_id": granted.playbackId, "playback_token": granted.playbackToken]))
            // Loaded: the class is on the TV, and the bar and remote show it, even if the member closed the player or
            // opened another page meanwhile
            guard let tv = session.tv, tv.generation == generation else { return }
            tv.loaded(self, playId: granted.playId, at: from)
            castStart(.chromecast)
            guard link == castLink else { return }
            hold()
            video.player?.pause()
            watching = .tv
            tvPlayId = granted.playId
            if live(attempt) { screen = .room }
        } catch {
            guard link == castLink, signedIn(generation) else { return }
            // The TV is left as it is. The bar and remote keep the class before only while the TV still plays it.
            session.tv?.loadFailed()
            guard live(attempt) else { return }
            // Back to the class page with Continue
            pauseHere()
            watching = .none
            screen = .before
            let said = await line(for: error)
            show(said, in: &self.error)
        }
    }

    private func signedIn(_ generation: Int) -> Bool {
        session.tv?.generation == generation
    }

    /// The class stops playing here, keeping its place, for Close or the TV.
    private func pauseHere() {
        guard watching == .local else { return }
        resumeMs = localMs
        hold()
        video.player?.pause()
    }

    /// The TV's receiver reports while it plays the class: this reporter first reports the time played here, then stops.
    private func hold() {
        guard let reporter else { return }
        reporter.paused()
        reporter.stop()
        self.reporter = nil
        restartReporter = true
    }

    private func endTv(finished: Bool = false) {
        guard watching == .tv else { return }
        watching = .none
        tvPlayId = nil
        if finished {
            resumeMs = 0
            Task { await finish() }
        } else {
            screen = .before
        }
    }

    /// The TV still has the class this page put there
    private var onTv: Bool {
        tvPlayId != nil && session.cast?.media == tvPlayId
    }

    /// The TV sends no status while the class plays on, so its place is read before the session goes.
    private func keepTvPlace() {
        guard onTv, let at = session.cast?.position, at > 0 else { return }
        resumeMs = at
    }

    /// Stops the class on the TV, only if it is still this sign-in's class there.
    func stopTv() {
        guard watching == .tv else { return }
        keepTvPlace()
        endTv()
        session.tv?.stop()
    }

    // MARK: On an AirPlay TV

    /// Play on TV: straight to the AirPlay TV the phone already plays to, when it takes video. True when the Choose a
    /// TV sheet is needed instead.
    func chooseTv() async -> Bool {
        guard AirPlay.link.audioRoute else { return true }
        return !(await playOnAirPlay())
    }

    /// AirPlay was chosen, or the picker closed, maybe cancelled. The API is asked for the class, which records a play,
    /// only once a clip that plays nowhere shows the TV takes video. The class's own player stays paused and muted
    /// until it shows on the TV too, so an AirPlay speaker or a route that drops leaves the phone silent. True when the
    /// class started, or its refusal is said.
    func playOnAirPlay() async -> Bool {
        guard !busy, watching != .tv else { return false }
        error = nil
        let current = attempt()
        busy = true
        defer { busy = false }
        // As the class's player has it, so the check clip can go to AirPlay the first time too
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        guard await AirPlay.link.preflight(), live(current) else { return false }
        do {
            let granted = try await usableGrant(nil)
            guard live(current) else { return false }
            // From the player: the class stops here, keeping its place
            pauseHere()
            load(granted)
            guard let player = video.player else { return false }
            player.isMuted = true
            guard await AirPlay.link.confirm(player), live(current) else {
                if video.player === player {
                    watching = .none
                    screen = .before
                    discard()
                }
                return false
            }
            airPlayStart = true
            watching = .local
            screen = .room
            externalPlayback(true)
            begin()
            return true
        } catch {
            guard live(current) else { return false }
            let said = await line(for: error)
            show(said, in: &self.error)
            return true
        }
    }

    /// A stream that never showed on the TV goes unplayed: nothing reports it and nothing plays here.
    private func discard() {
        airPlayStart = false
        watchers = []
        reporter?.stop()
        reporter = nil
        startAt = nil
        video.player?.replaceCurrentItem(with: nil)
    }

    /// The grant decides who plays what. The class page offers Play only to accounts with access, until the API lists
    /// classes granted to an account; a refusal is explained.
    private func line(for error: any Error) async -> String {
        // Without the account, the general line
        if (error as? APIError)?.code == "no_access", let me = try? await session.api.me() {
            return me.subscription != nil ? "Your membership is not active." : "You are not a member yet, so this class cannot play."
        }
        return session.line(for: error, Lines.with([
            "deleting": "This account is being deleted, so classes cannot play.",
            "mux_unavailable": "This class won't play right now. Try again in a few minutes.",
        ]), otherwise: "This class could not play. Check your connection and try again.")
    }
}
