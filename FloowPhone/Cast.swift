import Foundation
import GoogleCast

/// What the player sends our Cast receiver: one load of the play ID, as the website's Play on TV does.
struct CastLoad: Equatable {
    let contentID: String
    let title: String
    let startMs: Int
    let autoplay: Bool
    let customData: [String: String]
}

enum CastEvent: Equatable {
    /// A TV was chosen and its session started
    case connected
    /// The session ended or failed to start
    case disconnected
    /// Where the class has got to on the TV
    case position(Int)
    /// Whether the class plays or is paused on the TV
    case playing(Bool)
    /// The class played to its end on the TV
    case finished
    /// The class stopped on the TV for another reason: stopped from another phone or the TV, or failed
    case stopped(failed: Bool)
    /// Another phone put something else on the TV
    case replaced
    /// Another class page took the TV over: this one lets it go without touching it
    case released
}

/// What the remote asks of our class on the TV
enum CastControl: Equatable {
    case play, pause
    case seek(Int)
    /// The receiver's stream volume, 0 to 1
    case volume(Float)
}

/// The one seam between the player and the Google Cast SDK, so the tests and the stand-in API can fake the TV.
@MainActor
protocol CastLink: AnyObject {
    /// The connected TV's name
    var device: String? { get }
    /// The play ID of our class on the TV, once its load has completed and until it stops
    var media: String? { get }
    /// The sign-in's TV state the events go to
    var owner: AnyObject? { get set }
    var onEvent: (@MainActor (CastEvent) -> Void)? { get set }
    /// Where our loaded class has got to on the TV, estimated from its last status
    var position: Int? { get }
    /// Our class's stream volume on the TV
    var volume: Float? { get }
    /// Starts looking for TVs, without showing anything
    func discover()
    /// Opens Google's device picker. A chosen TV arrives as `.connected`.
    func choose()
    func load(_ request: CastLoad) async throws
    /// Sent only while `media` is still our class on the TV, in the media session it plays in
    func control(_ control: CastControl, of media: String)
    /// Stops the class on the TV and ends the session
    func stop()
    /// Stops following our load, leaving the session and the TV as they are. Ending the session instead would stop
    /// the receiver whenever this phone is its only sender.
    func detach()
}

struct CastFailed: Error {}

/// What a receiver media status means for our load, apart from the SDK so the tests can check it.
enum CastReading: Equatable {
    enum Idle { case none, finished, error, other }

    case ignore
    /// Our class plays in this media session
    case playing(session: Int)
    case finished
    case stopped(failed: Bool)

    /// `loaded` is our play ID once its load completed; `bound` the media session it plays in, once seen playing.
    static func of(loaded: String?, bound: Int?, idle: Idle?, content: String?, session: Int) -> CastReading {
        guard let loaded else { return .ignore }
        guard let bound else {
            // Until our class is seen playing, no end is ours: it may be the class before it ending late
            return idle == nil && content == loaded ? .playing(session: session) : .ignore
        }
        guard session == bound else {
            // Another sender's class in a new session; anything else from an older session is not ours
            return idle == nil && content != loaded ? .stopped(failed: false) : .ignore
        }
        switch idle {
        case nil: return content == loaded ? .playing(session: session) : .stopped(failed: false)
        case Idle.none?: return .ignore
        case Idle.finished?: return .finished
        case Idle.error?: return .stopped(failed: true)
        case Idle.other?: return .stopped(failed: false)
        }
    }

    /// Whether the receiver's current media session is our class's, so Stop may end it
    static func isOurs(loaded: String?, bound: Int?, session: Int?) -> Bool {
        loaded != nil && bound != nil && session == bound
    }
}

@MainActor
final class GoogleCast: NSObject, CastLink {
    var onEvent: (@MainActor (CastEvent) -> Void)?
    weak var owner: AnyObject?
    private let context: GCKCastContext
    private var loading: (request: GCKRequest, done: CheckedContinuation<Void, any Error>)?
    /// The play ID on the TV once our load has completed
    private var loadedID: String?
    /// The receiver's media session for our load, so an end of an earlier one is not taken for ours
    private var mediaSession: Int?
    /// Counts loads, detaches and session ends: a failed load restores the class before only if nothing came after it
    private var generation = 0

    /// Nil without a receiver app ID: Google's default receiver cannot play a play ID, so there is no Chromecast.
    static func make(appID: String) -> GoogleCast? {
        appID.isEmpty ? nil : GoogleCast(appID: appID)
    }

    private init(appID: String) {
        GCKCastContext.setSharedInstanceWith(GCKCastOptions(discoveryCriteria: GCKDiscoveryCriteria(applicationID: appID)))
        context = GCKCastContext.sharedInstance()
        super.init()
        context.sessionManager.add(self)
    }

    var device: String? {
        context.sessionManager.currentCastSession?.device.friendlyName
    }

    var media: String? { loadedID }

    var position: Int? {
        guard loadedID != nil, let client = context.sessionManager.currentCastSession?.remoteMediaClient,
              client.mediaStatus != nil else { return nil }
        return Int((client.approximateStreamPosition() * 1000).rounded())
    }

    var volume: Float? {
        guard loadedID != nil else { return nil }
        return context.sessionManager.currentCastSession?.remoteMediaClient?.mediaStatus?.volume
    }

    // Discovery waits until the member asks for a TV, so the local network prompt comes then
    func discover() {
        context.discoveryManager.startDiscovery()
    }

    func choose() {
        discover()
        context.presentCastDialog()
    }

    func control(_ control: CastControl, of media: String) {
        guard media == loadedID, let client = context.sessionManager.currentCastSession?.remoteMediaClient,
              CastReading.isOurs(loaded: loadedID, bound: mediaSession, session: client.mediaStatus?.mediaSessionID)
        else { return }
        switch control {
        case .play:
            _ = client.play()
        case .pause:
            _ = client.pause()
        case .seek(let ms):
            let options = GCKMediaSeekOptions()
            options.interval = Double(ms) / 1000
            _ = client.seek(with: options)
        case .volume(let level):
            _ = client.setStreamVolume(level)
        }
    }

    func load(_ request: CastLoad) async throws {
        guard let client = context.sessionManager.currentCastSession?.remoteMediaClient else { throw CastFailed() }
        let media = GCKMediaInformationBuilder(contentID: request.contentID)
        media.streamType = .buffered
        media.contentType = "application/x-mpegurl"
        let metadata = GCKMediaMetadata(metadataType: .generic)
        metadata.setString(request.title, forKey: kGCKMetadataKeyTitle)
        media.metadata = metadata
        media.customData = request.customData
        let data = GCKMediaLoadRequestDataBuilder()
        data.mediaInformation = media.build()
        data.startTime = Double(request.startMs) / 1000
        data.autoplay = NSNumber(value: request.autoplay)
        // A load still waiting is replaced, so its caller hears it failed rather than waiting forever
        settle(nil, CastFailed())
        client.add(self)
        let before = (loadedID, mediaSession)
        loadedID = nil
        mediaSession = nil
        generation += 1
        let mine = generation
        do {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
                let sent = client.loadMedia(with: data.build())
                sent.delegate = self
                loading = (sent, done)
            }
        } catch {
            // The TV refused the class and still plays the one before in its media session: that one stays ours, so the
            // remote keeps working. Not after a newer load or a detach.
            if mine == generation,
               CastReading.isOurs(loaded: before.0, bound: before.1, session: client.mediaStatus?.mediaSessionID) {
                (loadedID, mediaSession) = before
            }
            throw error
        }
        loadedID = request.contentID
        // The status that came with the load may already show our class playing
        if let status = client.mediaStatus, case .playing(let session) = reading(status) { mediaSession = session }
    }

    func stop() {
        let status = context.sessionManager.currentCastSession?.remoteMediaClient?.mediaStatus
        // Only our class: the TV may have moved on to another sender's
        guard CastReading.isOurs(loaded: loadedID, bound: mediaSession, session: status?.mediaSessionID) else {
            detach()
            return
        }
        context.sessionManager.endSessionAndStopCasting(true)
    }

    func detach() {
        generation += 1
        settle(nil, CastFailed())
        loadedID = nil
        mediaSession = nil
        context.sessionManager.currentCastSession?.remoteMediaClient?.remove(self)
    }

    private func settle(_ request: GCKRequest?, _ error: (any Error)?) {
        guard let loading, request == nil || request === loading.request else { return }
        self.loading = nil
        if let error { loading.done.resume(throwing: error) } else { loading.done.resume() }
    }

    private func ended() {
        generation += 1
        loadedID = nil
        mediaSession = nil
        settle(nil, CastFailed())
        onEvent?(.disconnected)
    }
}

extension GoogleCast: @preconcurrency GCKSessionManagerListener {
    func sessionManager(_ sessionManager: GCKSessionManager, didStart session: GCKSession) {
        onEvent?(.connected)
    }

    // The TV's place, while the session can still give it
    func sessionManager(_ sessionManager: GCKSessionManager, willEnd session: GCKSession) {
        if let position, position > 0 { onEvent?(.position(position)) }
    }

    // Only an end or a failure to start ends the class on the TV. A suspended session (the app in the background, a
    // network drop) carries on once it resumes, with the media listener on its client again.
    func sessionManager(_ sessionManager: GCKSessionManager, didResume session: GCKSession) {
        guard let client = context.sessionManager.currentCastSession?.remoteMediaClient else { return }
        client.add(self)
        _ = client.requestStatus()
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didEnd session: GCKSession, withError error: (any Error)?) {
        ended()
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didFailToStart session: GCKSession, withError error: any Error) {
        ended()
    }
}

extension GoogleCast: @preconcurrency GCKRemoteMediaClientListener {
    func remoteMediaClient(_ client: GCKRemoteMediaClient, didUpdate mediaStatus: GCKMediaStatus?) {
        guard let status = mediaStatus else { return }
        switch reading(status) {
        case .ignore:
            return
        case .playing(let session):
            mediaSession = session
            onEvent?(.position(Int((client.approximateStreamPosition() * 1000).rounded())))
            onEvent?(.playing(status.playerState != .paused))
        case .finished:
            onEvent?(.finished)
            loadedID = nil
            mediaSession = nil
        case .stopped(let failed):
            // Ended on the TV, or, while the TV still plays, another sender's class
            onEvent?(failed || status.playerState == .idle ? .stopped(failed: failed) : .replaced)
            loadedID = nil
            mediaSession = nil
        }
    }

    private func reading(_ status: GCKMediaStatus) -> CastReading {
        let idle: CastReading.Idle? = switch (status.playerState, status.idleReason) {
        case (.idle, .none): CastReading.Idle.none
        case (.idle, .finished): .finished
        case (.idle, .error): .error
        case (.idle, _): .other
        default: nil
        }
        return CastReading.of(loaded: loadedID, bound: mediaSession, idle: idle,
                              content: status.mediaInformation?.contentID, session: status.mediaSessionID)
    }
}

extension GoogleCast: @preconcurrency GCKRequestDelegate {
    func requestDidComplete(_ request: GCKRequest) {
        settle(request, nil)
    }

    func request(_ request: GCKRequest, didFailWithError error: GCKError) {
        settle(request, error)
    }

    func request(_ request: GCKRequest, didAbortWith abortReason: GCKRequestAbortReason) {
        settle(request, CastFailed())
    }
}
