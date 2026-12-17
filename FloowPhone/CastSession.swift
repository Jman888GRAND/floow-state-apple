import AVFoundation
import Combine
import Foundation
import Observation

/// The class this sign-in put on a Chromecast: the class page's remote and the bar on every screen read it. Each
/// sign-in gets a new one, numbered; ending it lets the TV go as it is. Only the class it loaded is ever controlled:
/// a TV playing something else, or something an earlier sign-in left there, gets no command.
@MainActor @Observable
final class CastSession {
    enum Row: Hashable {
        case airPlay
        /// No TV connected: Google's picker chooses one
        case chromecast
        /// A TV already connected, maybe playing something this sign-in did not put there. Its class loads straight
        /// away, so Google's dialog with the TV's controls never opens for it.
        case playOn(String)
    }

    let generation: Int
    private(set) var classId: String?
    private(set) var title = ""
    private(set) var tvName: String?
    private(set) var positionMs = 0
    private(set) var playing = false
    private(set) var volume: Float = 1
    /// Class pages that hide the bar: the one showing the remote, and the player and end screens
    private(set) var covering: Set<ObjectIdentifier> = []
    /// The play ID this sign-in put on the TV
    @ObservationIgnored private(set) var playId: String?
    @ObservationIgnored private let link: (any CastLink)?
    /// The class page that follows the TV
    @ObservationIgnored private weak var page: PlayerModel?

    init(generation: Int, link: (any CastLink)?) {
        self.generation = generation
        self.link = link
        link?.owner = self
        link?.onEvent = { [weak self] in self?.handle($0) }
    }

    private var owns: Bool { playId != nil && link?.media == playId }

    /// Where the class is on the TV now, between its status updates
    var estimate: Int { (owns ? link?.position : nil) ?? positionMs }

    func rows(airPlay: Bool) -> [Row] {
        var rows: [Row] = airPlay ? [.airPlay] : []
        if let link { rows.append(link.device.map(Row.playOn) ?? .chromecast) }
        return rows
    }

    /// The Choose a TV sheet opened: Google's discovery starts, so its picker has TVs to show
    func choosing() {
        link?.discover()
    }

    /// One class page follows the TV at a time: the one before lets it go without touching it.
    func follow(_ page: PlayerModel) {
        guard page !== self.page else { return }
        let before = self.page
        self.page = page
        before?.castEvent(.released)
    }

    /// `loader`'s class is on the TV. A page that took the TV from the bar while the load was out lets it go.
    func loaded(_ loader: PlayerModel, playId: String, at ms: Int) {
        if let before = page, before !== loader {
            page = nil
            before.castEvent(.released)
        }
        classId = loader.classId
        title = loader.title
        self.playId = playId
        tvName = link?.device
        positionMs = ms
        playing = true
        if let level = link?.volume { volume = level }
    }

    /// A class did not reach the TV. A grant refused before anything was sent leaves the class before as it was; a load
    /// that failed may have cost it its place on the TV, and then the bar and remote go and the load is no longer
    /// followed.
    func loadFailed() {
        guard !owns else { return }
        clear()
        link?.detach()
    }

    func togglePlay() {
        if send(playing ? .pause : .play) { playing.toggle() }
    }

    func skip(_ ms: Int) {
        let to = max(0, estimate + ms)
        if send(.seek(to)) { positionMs = to }
    }

    func setVolume(_ level: Float) {
        if send(.volume(level)) { volume = level }
    }

    /// Stops the class on the TV, only if it is still this sign-in's class there.
    func stop() {
        let owned = owns
        clear()
        if owned { link?.stop() }
    }

    func cover(_ page: AnyObject, _ on: Bool) {
        let id = ObjectIdentifier(page)
        guard covering.contains(id) != on else { return }
        if on { covering.insert(id) } else { covering.remove(id) }
    }

    /// Sign-out, a revoked session or a deleted account: nothing pending lands, the bar and remote go, and the TV
    /// carries on as it is. Ending Google's session instead would stop the TV when this phone is its only sender.
    func end() {
        if link?.owner === self {
            link?.owner = nil
            link?.onEvent = nil
        }
        link?.detach()
        let before = page
        page = nil
        before?.castEvent(.released)
        clear()
        covering = []
    }

    private func send(_ control: CastControl) -> Bool {
        guard owns, let playId, let link else { return false }
        link.control(control, of: playId)
        return true
    }

    private func clear() {
        classId = nil
        title = ""
        tvName = nil
        playId = nil
        positionMs = 0
        playing = false
    }

    private func handle(_ event: CastEvent) {
        let owned = owns
        page?.castEvent(event)
        switch event {
        case .position(let ms):
            if owned { positionMs = ms }
        case .playing(let on):
            if owned { playing = on }
        case .finished:
            guard owned else { return }
            clear()
            link?.stop()
        case .stopped, .replaced:
            guard playId != nil else { return }
            clear()
            link?.detach()
        case .disconnected:
            clear()
        case .connected, .released:
            break
        }
    }
}

/// AirPlay as the player sees it, apart from the system so the tests can fake it.
@MainActor
protocol AirPlayLink: AnyObject {
    /// An AirPlay TV or speaker can be chosen
    var available: Bool { get }
    /// The phone's audio already goes to AirPlay. Only a hint: a speaker counts too.
    var audioRoute: Bool { get }
    /// Looks for AirPlay TVs while a class page shows
    func detect(_ on: Bool)
    /// Whether AirPlay shows video, judged by a paused, muted black clip that asks nothing of the API
    func preflight() async -> Bool
    /// Whether this player shows on the AirPlay TV, waiting while AirPlay joins
    func confirm(_ player: AVPlayer) async -> Bool
    /// Whether this player shows on the AirPlay TV now
    func showing(_ player: AVPlayer) -> Bool
}

enum AirPlay {
    @MainActor static var link: any AirPlayLink = SystemAirPlay()
}

@MainActor @Observable
final class SystemAirPlay: AirPlayLink {
    private(set) var available = false
    private let detector = AVRouteDetector()
    @ObservationIgnored private var detecting = 0
    @ObservationIgnored private var watch: AnyCancellable?
    /// Joining an AirPlay TV takes a few seconds
    private static let wait = DispatchQueue.SchedulerTimeType.Stride.seconds(6)

    init() {
        watch = NotificationCenter.default
            .publisher(for: .AVRouteDetectorMultipleRoutesDetectedDidChange, object: detector)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.routesChanged() }
    }

    var audioRoute: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
    }

    // Route detection uses power, so it runs only while a class page shows
    func detect(_ on: Bool) {
        detecting = max(0, detecting + (on ? 1 : -1))
        detector.isRouteDetectionEnabled = detecting > 0
        routesChanged()
    }

    private func routesChanged() {
        available = detecting > 0 && detector.multipleRoutesDetected
    }

    func preflight() async -> Bool {
        guard let clip = await BlackClip.url() else { return false }
        defer { try? FileManager.default.removeItem(at: clip) }
        let player = AVPlayer(url: clip)
        player.isMuted = true
        let shown = await confirm(player)
        player.replaceCurrentItem(with: nil)
        return shown
    }

    func showing(_ player: AVPlayer) -> Bool {
        player.isExternalPlaybackActive
    }

    func confirm(_ player: AVPlayer) async -> Bool {
        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            var watch: AnyCancellable?
            watch = player.publisher(for: \.isExternalPlaybackActive)
                .filter { $0 }
                .merge(with: Just(false).delay(for: Self.wait, scheduler: DispatchQueue.main))
                .first()
                .receive(on: DispatchQueue.main)
                .sink { shown in
                    done.resume(returning: shown)
                    watch = nil
                }
        }
    }
}

/// A one-second black clip made on the phone, for the AirPlay check: no people, no brand, no network. Each check gets
/// its own file, which the caller deletes, so a clip left half-written is never played.
enum BlackClip {
    static func url() async -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("airplay-check-\(UUID().uuidString).mov")
        if await write(url) { return url }
        try? FileManager.default.removeItem(at: url)
        return nil
    }

    private static func write(_ url: URL) async -> Bool {
        let size = 64
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return false }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size, AVVideoHeightKey: size,
        ])
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, size, size, kCVPixelFormatType_32BGRA, nil, &buffer)
        guard let buffer else { return false }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) { memset(base, 0, CVPixelBufferGetDataSize(buffer)) }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        for _ in 0..<100 where !input.isReadyForMoreMediaData {
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard frames.append(buffer, withPresentationTime: .zero) else { return false }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            writer.finishWriting { done.resume() }
        }
        return writer.status == .completed
    }
}
