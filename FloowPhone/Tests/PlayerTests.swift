import AVFoundation
import FloowKit
import Foundation
import Testing
@testable import FloowPhone

/// A clock the test moves, and the reporter's 15 s tick, fired by hand.
@MainActor private final class TestClock {
    var ms = Int(Date().timeIntervalSince1970 * 1000)
    var ticks: [@MainActor @Sendable () -> Void] = []

    func tick() {
        for tick in ticks { tick() }
    }
}

/// What VoiceOver was asked to say
@MainActor private final class Said {
    var lines: [String] = []
}

/// A player that counts the model's pauses, as the stand-in stream cannot play and so cannot show one.
private final class PauseCountingPlayer: AVPlayer {
    final class Count: @unchecked Sendable {
        var value = 0
    }

    let pauses = Count()

    override func pause() {
        pauses.value += 1
        super.pause()
    }
}

// In the PhoneTests suite, so these run one at a time against the one stand-in API.
extension PhoneTests {
    private func makePlayer(_ classId: String, cast: FixtureCast? = nil) async throws -> (PlayerModel, TestClock, Session) {
        let session = Session.fixture(.member, token: "tok", cast: cast)
        let clock = TestClock()
        let model = PlayerModel(classId: classId, session: session, now: { clock.ms },
                                schedule: { _, tick in
                                    clock.ticks.append(tick)
                                    return {}
                                })
        model.title = FixtureAPI.classes.first { $0.id == classId }?.title ?? ""
        model.restore(try await session.api.progress(classId: classId))
        return (model, clock, session)
    }

    private func json(_ request: FixtureAPI.Request?) -> NSDictionary? {
        request?.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
    }

    private func grants(_ classId: String) -> [FixtureAPI.Request] {
        FixtureAPI.requests.filter { $0.method == "POST" && $0.path == "/api/play/\(classId)" }
    }

    private func reports(_ classId: String) -> [FixtureAPI.Request] {
        FixtureAPI.requests.filter { $0.path == "/api/plays/play.\(classId)/report" }
    }

    private func castStarts() -> [NSDictionary?] {
        FixtureAPI.requests.filter { $0.method == "POST" && $0.path == "/api/events" }.map(json)
    }

    private func until(_ done: @MainActor () -> Bool) async throws {
        for _ in 0..<500 where !done() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(done())
    }

    // MARK: Play

    @Test func playStartsAtTheResumePositionAndReportsAfter15Seconds() async throws {
        let (model, clock, _) = try await makePlayer("c-bi-1")
        #expect(model.resumeMs == 754_000)
        await model.play()
        #expect(model.screen == .room)
        #expect(model.watching == .local)
        #expect(model.startAt == 754_000)
        let grant = grants("c-bi-1")
        #expect(grant.count == 1)
        #expect(grant.first?.authorization == "Bearer tok")
        #expect(json(grant.first) == [:] as NSDictionary)
        #expect(reports("c-bi-1").isEmpty)

        model.playerStatus(.playing)
        clock.ms += 15_000
        clock.tick()
        try await until { reports("c-bi-1").count == 1 }
        let report = reports("c-bi-1").first
        #expect(report?.authorization == "Play rc.c-bi-1")
        #expect(json(report) == ["seq": 1, "position_ms": 754_000, "played_ms_delta": 15_000] as NSDictionary)
    }

    @Test func finishedClassStartsAtTheBeginning() async throws {
        let (model, _, _) = try await makePlayer("c-strength-1")
        #expect(model.resumeMs == 0)
        await model.play()
        #expect(model.startAt == 0)
    }

    @Test func refusedPlaySaysWhy() async throws {
        let session = Session.fixture(.lapsed, token: "tok")
        let model = PlayerModel(classId: "c-bi-1", session: session)
        await model.play()
        #expect(model.screen == .before)
        #expect(model.error == "Your membership is not active.")
        #expect(model.video.player == nil)
    }

    // MARK: Accounts without a membership

    @Test func nonMemberGetsAPlainLineAndNothingPlays() async throws {
        let session = Session.fixture(.visitor, token: "tok")
        let model = PlayerModel(classId: "c-bi-1", session: session)
        await model.play()
        #expect(grants("c-bi-1").count == 1)
        #expect(model.error == "You are not a member yet, so this class cannot play.")
        #expect(model.screen == .before)
        #expect(model.watching == .none)
        #expect(model.video.player == nil)
    }

    @Test func refusalWhoseAccountCannotLoadGetsTheGeneralLine() async throws {
        let session = Session.fixture(.visitor, token: "tok")
        FixtureAPI.offline("/api/me")
        let model = PlayerModel(classId: "c-bi-1", session: session)
        await model.play()
        #expect(model.error == "This class could not play. Check your connection and try again.")
        #expect(model.video.player == nil)
    }

    @Test func nonMemberPlaysAClassGrantedToThem() async throws {
        let session = Session.fixture(.visitor, token: "tok")
        FixtureAPI.grant("c-bi-1")
        let model = PlayerModel(classId: "c-bi-1", session: session)
        await model.play()
        #expect(model.error == nil)
        #expect(model.screen == .room)
        #expect(model.watching == .local)
        #expect(model.video.player?.currentItem != nil)
    }

    @Test func nonMemberAccountSaysTheyAreNotAMember() async {
        let session = Session.fixture(.visitor, token: "tok")
        let model = AccountModel()
        await model.load(session)
        #expect(model.loadError == nil)
        #expect(model.planLines == ["You are not a member yet."])
    }

    // MARK: End screen

    @Test func endScreenThanksAndShowsTheNextClassWithoutPlayingIt() async throws {
        let (model, clock, session) = try await makePlayer("c-strength-1")
        await model.play()
        model.playerStatus(.playing)
        clock.ms += 20_000
        await model.ended()
        #expect(model.screen == .end)
        #expect(model.watching == .none)
        #expect(model.resumeMs == 0)
        #expect(model.next?.id == "c-bi-1")
        try await until { reports("c-strength-1").count == 1 }
        #expect(json(reports("c-strength-1").first)
                == ["seq": 1, "position_ms": 0, "played_ms_delta": 20_000, "final": true] as NSDictionary)
        // Nothing plays on: no item in the player and no second grant
        #expect(model.video.player?.currentItem == nil)
        #expect(grants("c-strength-1").count == 1)

        model.done()
        #expect(model.screen == .before)
        #expect(session.place == .today)
    }

    @Test func endScreenShowsTheNextClassWithItsPicture() async throws {
        let (model, _, _) = try await makePlayer("c-strength-1")
        await model.play()
        await model.ended()
        #expect(model.next?.id == "c-bi-1")
        #expect(model.next?.thumbURL != nil)
        #expect(model.next?.thumbURL == FixtureAPI.thumb("c-bi-1"))
    }

    @Test func endScreenLeavesOutTodaysClassWhenItIsThisOne() async throws {
        let (model, _, _) = try await makePlayer("c-bi-1")
        await model.play()
        await model.ended()
        #expect(model.screen == .end)
        #expect(model.next == nil)
    }

    // MARK: Background audio

    @Test func playbackKeepsGoingInTheBackgroundForAirPlay() async throws {
        let (model, _, _) = try await makePlayer("c-bi-1")
        await model.play()
        #expect(AVAudioSession.sharedInstance().category == .playback)
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String]
        #expect(modes?.contains("audio") == true)
    }

    @Test func airPlayCountsOneCastStartPerConnection() async throws {
        let (model, _, _) = try await makePlayer("c-bi-1")
        await model.play()
        model.externalPlayback(true)
        // Reselecting the connected TV announces it again
        model.externalPlayback(true)
        try await until { castStarts().count == 1 }
        #expect(castStarts().first == ["name": "cast_start", "props": ["class_id": "c-bi-1", "target": "airplay"]] as NSDictionary)
        try await Task.sleep(for: .milliseconds(300))
        #expect(castStarts().count == 1)

        model.externalPlayback(false)
        model.externalPlayback(true)
        try await until { castStarts().count == 2 }
    }

    // MARK: Plays from outside the player

    @Test func aPlayFromOutsideWhileThePlayerIsClosedPausesAndReportsNothing() async throws {
        let (model, clock, _) = try await makePlayer("c-bi-1")
        #expect(model.video.allowsPictureInPicturePlayback == false)
        await model.play()
        model.close()
        try await Task.sleep(for: .milliseconds(300))
        let before = reports("c-bi-1").count

        // The lock screen, Control Centre or headphones play the paused player
        model.video.player?.play()
        model.playerStatus(.playing)
        #expect(model.video.player?.rate == 0)
        clock.ms += 15_000
        clock.tick()
        try await Task.sleep(for: .milliseconds(300))
        #expect(reports("c-bi-1").count == before)
    }

    @Test func aPlayFromOutsideWhileTheClassIsOnTheTVPausesAndReportsNothing() async throws {
        let cast = FixtureCast()
        let (model, clock, _) = try await makePlayer("c-bi-1", cast: cast)
        await model.play()
        model.playOnTv()
        cast.connect("Living room")
        try await until { model.watching == .tv }
        try await Task.sleep(for: .milliseconds(300))
        let before = reports("c-bi-1").count

        model.video.player?.play()
        model.playerStatus(.playing)
        #expect(model.video.player?.rate == 0)
        #expect(model.watching == .tv)
        clock.ms += 15_000
        clock.tick()
        try await Task.sleep(for: .milliseconds(300))
        #expect(reports("c-bi-1").count == before)
    }

    // MARK: Chromecast

    @Test func castSettingsComeFromTheBuild() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "FloowCastAppID") as? String == "F00DCAFE")
        #expect(Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String]
                == ["_googlecast._tcp", "_F00DCAFE._googlecast._tcp"])
        let why = Bundle.main.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String
        #expect(why?.isEmpty == false)
        // No receiver app ID, no Chromecast
        #expect(GoogleCast.make(appID: "") == nil)
    }

    @Test func playOnTVOpensThePickerBeforeAskingForTheClass() async throws {
        let cast = FixtureCast()
        let (model, _, _) = try await makePlayer("c-bi-1", cast: cast)
        model.playOnTv()
        #expect(cast.chosen == 1)
        #expect(grants("c-bi-1").isEmpty)

        cast.connect("Living room")
        try await until { model.watching == .tv }
        #expect(json(grants("c-bi-1").first) == ["casting": "chromecast"] as NSDictionary)
        #expect(cast.loads == [CastLoad(
            contentID: "play.c-bi-1", title: "Morning flow", startMs: 754_000, autoplay: true,
            customData: ["play_id": "play.c-bi-1", "report_credential": "rc.c-bi-1",
                         "playback_id": "pb.c-bi-1", "playback_token": "pt.c-bi-1"])])
        #expect(model.screen == .room)
        #expect(model.video.player == nil)
    }

    @Test func connectingATVStopsTheAppsReporter() async throws {
        let cast = FixtureCast()
        let (model, clock, _) = try await makePlayer("c-bi-1", cast: cast)
        await model.play()
        model.playerStatus(.playing)
        clock.ms += 15_000
        clock.tick()
        try await until { reports("c-bi-1").count == 1 }

        clock.ms += 5_000
        model.playOnTv()
        cast.connect("Living room")
        try await until { model.watching == .tv }
        // Before the load: the time played here is reported, then the reporter stops
        try await until { reports("c-bi-1").count == 2 }
        #expect(json(reports("c-bi-1").last) == ["seq": 2, "position_ms": 754_000, "played_ms_delta": 5_000] as NSDictionary)
        #expect(cast.loads.first?.startMs == 754_000)
        #expect(model.video.player?.rate == 0)

        clock.ms += 15_000
        model.playerStatus(.playing)
        clock.tick()
        try await Task.sleep(for: .milliseconds(300))
        #expect(reports("c-bi-1").count == 2)
    }

    @Test func aLoadThatFailsLeavesTheTVAlone() async throws {
        let cast = FixtureCast()
        cast.loadError = URLError(.timedOut)
        let (model, _, _) = try await makePlayer("c-bi-1", cast: cast)
        model.playOnTv()
        cast.connect("Living room")
        try await until { cast.detaches == 1 }
        // Ending the session would stop the receiver when this phone is its only sender
        #expect(cast.device == "Living room")
        #expect(cast.stops == 0)
        #expect(model.screen == .before)
        #expect(model.watching == .none)
        #expect(model.resumeMs == 754_000)
        #expect(model.error == "This class could not play. Check your connection and try again.")
    }

    /// Morning flow is on the TV and a second class tries to take its place. The bar and remote still work Morning flow.
    private func expectMorningFlowStillOurs(_ session: Session, _ cast: FixtureCast) throws {
        let tv = try #require(session.tv)
        #expect(tv.classId == "c-bi-1")
        #expect(cast.receiving == "play.c-bi-1")
        tv.togglePlay()
        #expect(cast.sent == [.init(control: .pause, media: "play.c-bi-1")])
        tv.stop()
        #expect(cast.stops == 1)
    }

    @Test func aRefusedGrantForASecondClassKeepsTheRemoteForTheClassOnTheTV() async throws {
        let cast = FixtureCast()
        let (first, _, session) = try await makePlayer("c-bi-1", cast: cast)
        first.playOnTv()
        cast.connect("Living room")
        try await until { first.watching == .tv }
        FixtureAPI.offline("/api/play/c-bi-2")
        let second = PlayerModel(classId: "c-bi-2", session: session)
        second.playOnTv()
        try await until { second.error != nil }
        // Nothing went to the TV
        #expect(cast.loads.count == 1)
        #expect(cast.detaches == 0)
        try expectMorningFlowStillOurs(session, cast)
    }

    @Test func aFailedLoadOfASecondClassKeepsTheRemoteWhileTheTVStillPlaysTheFirst() async throws {
        let cast = FixtureCast()
        let (first, _, session) = try await makePlayer("c-bi-1", cast: cast)
        first.playOnTv()
        cast.connect("Living room")
        try await until { first.watching == .tv }
        cast.loadError = URLError(.timedOut)
        let second = PlayerModel(classId: "c-bi-2", session: session)
        second.playOnTv()
        try await until { second.error != nil }
        #expect(cast.loads.count == 2)
        try expectMorningFlowStillOurs(session, cast)
    }

    @Test func aFailedLoadThatLeftTheTVEmptyTakesTheBarAndRemoteAway() async throws {
        let cast = FixtureCast()
        let (first, _, session) = try await makePlayer("c-bi-1", cast: cast)
        first.playOnTv()
        cast.connect("Living room")
        try await until { first.watching == .tv }
        let tv = try #require(session.tv)
        cast.loadError = URLError(.timedOut)
        cast.loadClearsTv = true
        let second = PlayerModel(classId: "c-bi-2", session: session)
        second.playOnTv()
        try await until { second.error != nil }
        #expect(tv.classId == nil)
        tv.togglePlay()
        tv.stop()
        #expect(cast.sent.isEmpty)
        #expect(cast.stops == 0)
        #expect(cast.device == "Living room")
    }

    @Test func stopSendsStopAndTheAppReportsAgainOnlyOnceItPlaysHere() async throws {
        let cast = FixtureCast()
        let (model, clock, _) = try await makePlayer("c-bi-1", cast: cast)
        await model.play()
        model.playOnTv()
        cast.connect("Living room")
        try await until { model.watching == .tv }
        cast.send(.position(800_000))
        #expect(model.resumeMs == 800_000)

        model.stopTv()
        #expect(cast.stops == 1)
        #expect(cast.detaches == 0)
        #expect(model.screen == .before)
        #expect(model.watching == .none)
        #expect(model.resumeMs == 800_000)

        // The report sent as the TV took over has arrived
        try await until { reports("c-bi-1").count == 1 }
        let before = reports("c-bi-1").count
        clock.tick()
        await model.play()
        #expect(model.startAt == 800_000)
        clock.tick()
        #expect(reports("c-bi-1").count == before)

        // A real playing event here starts a reporter numbered from the clock
        let restartedAt = clock.ms
        model.playerStatus(.playing)
        clock.ms += 15_000
        clock.tick()
        try await until { reports("c-bi-1").count == before + 1 }
        #expect(json(reports("c-bi-1").last)
                == ["seq": restartedAt + 1, "position_ms": 800_000, "played_ms_delta": 15_000] as NSDictionary)
    }

    @Test func theClassEndingOnTheTVStopsItAndShowsTheEndScreen() async throws {
        let cast = FixtureCast()
        let (model, _, _) = try await makePlayer("c-strength-1", cast: cast)
        model.playOnTv()
        cast.connect("Living room")
        try await until { model.watching == .tv }
        cast.send(.finished)
        try await until { model.screen == .end }
        #expect(cast.stops == 1)
        #expect(model.resumeMs == 0)
    }

    @Test func aClassLoadedOnTheTVCountsOneCastStart() async throws {
        let cast = FixtureCast()
        let (model, _, _) = try await makePlayer("c-bi-1", cast: cast)
        model.playOnTv()
        cast.connect("Living room")
        try await until { model.watching == .tv }
        try await until { castStarts().count == 1 }
        #expect(castStarts().first == ["name": "cast_start", "props": ["class_id": "c-bi-1", "target": "chromecast"]] as NSDictionary)
    }

    @Test func aRefusedTVGrantFromThePlayerPausesHereAndStopsReporting() async throws {
        let cast = FixtureCast()
        let (model, clock, _) = try await makePlayer("c-bi-1", cast: cast)
        await model.play()
        let spy = PauseCountingPlayer()
        model.video.player = spy
        // Playing here, as the player reports it
        model.playerStatus(.playing)
        let pausesBefore = spy.pauses.value
        // The grant from Play here runs out within the minute, so Play on TV asks again, and that fails
        clock.ms += 3_600_000
        FixtureAPI.offline("/api/play/c-bi-1")
        model.playOnTv()
        cast.connect("Living room")
        try await until { model.error != nil }
        #expect(model.error == "This class could not play. Check your connection and try again.")
        #expect(grants("c-bi-1").count == 2)
        #expect(cast.loads.isEmpty)
        #expect(cast.detaches == 1)
        #expect(cast.device == "Living room")
        #expect(cast.stops == 0)
        #expect(model.screen == .before)
        #expect(model.watching == .none)
        #expect(model.resumeMs == 754_000)
        #expect(spy.pauses.value > pausesBefore)

        // The time played here is reported, then nothing more
        try await until { reports("c-bi-1").count == 1 }
        clock.ms += 15_000
        clock.tick()
        try await Task.sleep(for: .milliseconds(300))
        #expect(reports("c-bi-1").count == 1)
    }

    @Test func stopSavesWhereTheTVHadGotToWithoutAnyStatusFromIt() async throws {
        let cast = FixtureCast()
        let (model, _, _) = try await makePlayer("c-bi-1", cast: cast)
        model.playOnTv()
        cast.connect("Living room")
        try await until { model.watching == .tv }
        // Twelve and a half minutes on the TV, and no status since the load
        cast.position = 1_504_000
        model.stopTv()
        #expect(cast.stops == 1)
        #expect(model.resumeMs == 1_504_000)
    }

    @Test func aClassStoppedOnTheTVSavesWhereItHadGotTo() async throws {
        let cast = FixtureCast()
        let (model, _, _) = try await makePlayer("c-bi-1", cast: cast)
        model.playOnTv()
        cast.connect("Living room")
        try await until { model.watching == .tv }
        cast.position = 1_504_000
        cast.send(.stopped(failed: false))
        #expect(cast.detaches == 1)
        #expect(cast.device == "Living room")
        #expect(model.screen == .before)
        #expect(model.resumeMs == 1_504_000)
    }

    @Test func aTVSessionThatEndsSavesWhereTheClassHadGotTo() async throws {
        let cast = FixtureCast()
        let (model, _, _) = try await makePlayer("c-bi-1", cast: cast)
        model.playOnTv()
        cast.connect("Living room")
        try await until { model.watching == .tv }
        cast.position = 1_504_000
        // The TV is switched off: the session ends, as from another phone
        cast.sessionEnded()
        #expect(model.watching == .none)
        #expect(model.screen == .before)
        #expect(model.resumeMs == 1_504_000)
    }

    @Test func aPlayHereWhileTheTVLoadsPausesAndReportsNothing() async throws {
        let cast = FixtureCast()
        cast.connect("Living room")
        let (model, clock, _) = try await makePlayer("c-bi-1", cast: cast)
        await model.play()
        let spy = PauseCountingPlayer()
        model.video.player = spy
        model.playerStatus(.playing)
        clock.ms += 5_000
        cast.holdLoads = true
        model.playOnTv()
        try await until { cast.loads.count == 1 }
        // The time played here is reported as the TV takes over
        try await until { reports("c-bi-1").count == 1 }

        // The lock screen plays the class here while the TV is still loading it
        let pausesBefore = spy.pauses.value
        model.playerStatus(.playing)
        #expect(spy.pauses.value > pausesBefore)
        clock.ms += 15_000
        clock.tick()
        try await Task.sleep(for: .milliseconds(300))
        #expect(reports("c-bi-1").count == 1)

        cast.finishLoad()
        try await until { model.watching == .tv }
    }

    @Test func aSecondClassOnTheTVTakesItFromTheFirstPage() async throws {
        let cast = FixtureCast()
        let (first, _, session) = try await makePlayer("c-bi-1", cast: cast)
        first.playOnTv()
        cast.connect("Living room")
        try await until { first.watching == .tv }

        let second = PlayerModel(classId: "c-strength-1", session: session)
        second.title = "Long strength"
        second.playOnTv()
        try await until { second.watching == .tv }
        // The first page lets the TV go without touching it
        #expect(first.watching == .none)
        #expect(first.screen == .before)

        // Only the class on the TV ends there
        cast.send(.finished)
        try await until { second.screen == .end }
        #expect(first.screen == .before)
        #expect(cast.stops == 1)
    }

    @Test func stopLeavesAClassAnotherPhoneLoadedOnTheTV() async throws {
        let cast = FixtureCast()
        let (model, _, _) = try await makePlayer("c-bi-1", cast: cast)
        model.playOnTv()
        cast.connect("Living room")
        try await until { model.watching == .tv }
        cast.position = 1_504_000
        cast.otherSenderLoads("play.someone-else")
        model.stopTv()
        #expect(cast.stops == 0)
        #expect(model.watching == .none)
        #expect(model.screen == .before)
        // The TV's place is that other class's, not this one's
        #expect(model.resumeMs == 754_000)
    }

    // MARK: A stream that fails here

    @Test func aStreamThatFailsStopsTheClockAndPlaysAgainOnTheSameGrant() async throws {
        let (model, clock, _) = try await makePlayer("c-bi-1")
        await model.play()
        model.playerStatus(.playing)
        clock.ms += 5_000
        let failed = model.video.player?.currentItem
        model.streamFailed()
        #expect(model.screen == .before)
        #expect(model.watching == .none)
        #expect(model.resumeMs == 754_000)
        #expect(model.error == "This class stopped playing. Press Continue to carry on.")
        try await until { reports("c-bi-1").count == 1 }
        #expect(json(reports("c-bi-1").first) == ["seq": 1, "position_ms": 754_000, "played_ms_delta": 5_000] as NSDictionary)
        clock.ms += 15_000
        clock.tick()
        try await Task.sleep(for: .milliseconds(300))
        #expect(reports("c-bi-1").count == 1)

        let restartedAt = clock.ms
        await model.play()
        #expect(grants("c-bi-1").count == 1)
        #expect(model.error == nil)
        #expect(model.screen == .room)
        #expect(model.startAt == 754_000)
        let item = try #require(model.video.player?.currentItem)
        #expect(item !== failed)
        // The same play reports on, numbered above what it sent before
        model.playerStatus(.playing)
        clock.ms += 15_000
        clock.tick()
        try await until { reports("c-bi-1").count == 2 }
        #expect(json(reports("c-bi-1").last)
                == ["seq": restartedAt + 1, "position_ms": 754_000, "played_ms_delta": 15_000] as NSDictionary)
    }

    @Test func aStreamThatFailsNamesTheButtonThePageShowsAndIsAnnounced() async throws {
        let said = Said()
        let real = announcer
        announcer = { said.lines.append($0) }
        defer { announcer = real }
        // Left part way: the button reads Continue
        let (partWay, _, _) = try await makePlayer("c-bi-1")
        await partWay.play()
        partWay.streamFailed()
        #expect(partWay.canContinue)
        #expect(partWay.error == "This class stopped playing. Press Continue to carry on.")
        // Under a second in: the button reads Play
        let (fresh, _, _) = try await makePlayer("c-bi-1")
        await fresh.playFromStart()
        fresh.streamFailed()
        #expect(!fresh.canContinue)
        #expect(fresh.error == "This class stopped playing. Press Play to carry on.")
        #expect(said.lines == ["This class stopped playing. Press Continue to carry on.",
                               "This class stopped playing. Press Play to carry on."])
    }

    @Test func startFromTheBeginningKeepsTheSavedPlaceUntilTheClassCanPlay() async throws {
        let (model, _, _) = try await makePlayer("c-bi-1")
        FixtureAPI.offline("/api/play/c-bi-1")
        await model.playFromStart()
        #expect(model.error == "This class could not play. Check your connection and try again.")
        #expect(model.canContinue)
        #expect(model.resumeMs == 754_000)

        FixtureAPI.online("/api/play/c-bi-1")
        await model.playFromStart()
        #expect(model.screen == .room)
        #expect(model.startAt == 0)
    }

    @Test func aStreamThatFailsAfterItsGrantRanOutPlaysOnANewGrant() async throws {
        let (model, clock, _) = try await makePlayer("c-bi-1")
        await model.play()
        model.streamFailed()
        clock.ms += 3_600_000
        await model.play()
        #expect(grants("c-bi-1").count == 2)
        #expect(model.screen == .room)
        #expect(model.startAt == 754_000)
        #expect(model.video.player?.currentItem != nil)
    }

    @Test func aStreamThatFailsAfterCloseStartsAgainOnPlay() async throws {
        let (model, _, _) = try await makePlayer("c-bi-1")
        await model.play()
        model.close()
        let failed = model.video.player?.currentItem
        model.streamFailed()
        await model.play()
        #expect(grants("c-bi-1").count == 1)
        #expect(model.screen == .room)
        let item = try #require(model.video.player?.currentItem)
        #expect(item !== failed)
        #expect(model.startAt == 754_000)
    }

    @Test func playAfterTheGrantRanOutGetsANewGrant() async throws {
        let (model, clock, _) = try await makePlayer("c-bi-1")
        await model.play()
        let first = model.video.player?.currentItem
        model.close()
        clock.ms += 3_600_000
        await model.play()
        #expect(grants("c-bi-1").count == 2)
        #expect(model.screen == .room)
        #expect(model.video.player?.currentItem !== first)
    }

    @Test func aSecondClassOnTheTVWhileTheFirstStillLoadsFreesTheFirstPage() async throws {
        let cast = FixtureCast()
        cast.connect("Living room")
        let (first, _, session) = try await makePlayer("c-bi-1", cast: cast)
        cast.holdLoads = true
        first.playOnTv()
        try await until { cast.loads.count == 1 }

        let second = PlayerModel(classId: "c-strength-1", session: session)
        second.title = "Long strength"
        second.playOnTv()
        try await until { cast.loads.count == 2 }
        // The first load is replaced: its page is free again and leaves the TV to the second
        try await until { !first.busy }
        #expect(first.watching == .none)
        #expect(cast.detaches == 0)
        cast.finishLoad()
        try await until { second.watching == .tv }
        #expect(cast.detaches == 0)
    }

    @Test func aClassEndOnTheTVForMediaThisPageDidNotLoadIsIgnored() async throws {
        let cast = FixtureCast()
        let (model, _, _) = try await makePlayer("c-bi-1", cast: cast)
        model.playOnTv()
        cast.connect("Living room")
        try await until { model.watching == .tv }
        cast.otherSenderLoads("play.someone-else")
        cast.send(.finished)
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.screen == .room)
        #expect(model.resumeMs == 754_000)
    }

    @Test func aStreamFailureWhileTheTVLoadsIsIgnored() async throws {
        let cast = FixtureCast()
        cast.connect("Living room")
        let (model, _, _) = try await makePlayer("c-bi-1", cast: cast)
        await model.play()
        model.playerStatus(.playing)
        cast.holdLoads = true
        model.playOnTv()
        try await until { cast.loads.count == 1 }
        model.streamFailed()
        #expect(model.error == nil)
        cast.finishLoad()
        try await until { model.watching == .tv }
        #expect(model.screen == .room)
        #expect(model.error == nil)
    }

    @Test func aStreamRefusedWith403PlaysAgainOnANewGrant() async throws {
        let (model, _, _) = try await makePlayer("c-bi-1")
        await model.play()
        // How AVPlayer reports an HLS request refused with HTTP 403
        let forbidden = NSError(domain: AVFoundationErrorDomain, code: -11800,
                                userInfo: [NSUnderlyingErrorKey: NSError(domain: "CoreMediaErrorDomain", code: -12660)])
        model.streamFailed(forbidden)
        await model.play()
        #expect(grants("c-bi-1").count == 2)
        #expect(model.screen == .room)
    }

    @Test func aClassEndFromTheClassBeforeIsNotTakenForTheNewLoad() {
        // The new load completed; the receiver's last word on the class before it, in session 7, arrives late
        #expect(CastReading.of(loaded: "play.b", bound: nil, idle: .finished, content: nil, session: 7) == .ignore)
        #expect(CastReading.of(loaded: "play.b", bound: nil, idle: .other, content: nil, session: 7) == .ignore)
        // The new class playing binds it to its own session
        #expect(CastReading.of(loaded: "play.b", bound: nil, idle: nil, content: "play.b", session: 8) == .playing(session: 8))
        // Once bound, only that session's end counts
        #expect(CastReading.of(loaded: "play.b", bound: 8, idle: .finished, content: nil, session: 7) == .ignore)
        #expect(CastReading.of(loaded: "play.b", bound: 8, idle: .finished, content: "play.b", session: 8) == .finished)
        #expect(CastReading.of(loaded: "play.b", bound: 8, idle: .error, content: "play.b", session: 8) == .stopped(failed: true))
        // Another sender's class in a new session
        #expect(CastReading.of(loaded: "play.b", bound: 8, idle: nil, content: "play.x", session: 9) == .stopped(failed: false))
    }

    @Test func stopEndsOnlyTheMediaSessionOurClassIsBoundTo() {
        #expect(!CastReading.isOurs(loaded: "play.b", bound: nil, session: 7))
        #expect(!CastReading.isOurs(loaded: "play.b", bound: 8, session: 9))
        #expect(!CastReading.isOurs(loaded: nil, bound: nil, session: 8))
        #expect(CastReading.isOurs(loaded: "play.b", bound: 8, session: 8))
    }

    @Test func aPageThatLosesTheTVKeepsWhereItsClassHadGotTo() async throws {
        let cast = FixtureCast()
        let (first, _, session) = try await makePlayer("c-bi-1", cast: cast)
        first.playOnTv()
        cast.connect("Living room")
        try await until { first.watching == .tv }
        cast.position = 1_504_000
        let second = PlayerModel(classId: "c-strength-1", session: session)
        second.title = "Long strength"
        second.playOnTv()
        #expect(first.watching == .none)
        #expect(first.resumeMs == 1_504_000)
    }

    @Test func theAppLinksNoMuxModule() {
        // Mux Data's monitor and its core: nothing of Mux's is in the app to start
        #expect(NSClassFromString("MUXSDKStats") == nil)
        #expect(NSClassFromString("MUXSDKCore") == nil)
    }

    @Test func theStreamIsMuxsSignedURL() throws {
        #expect(StreamURL.of(playbackId: "pb_abc123", token: "h.p.s").absoluteString
                == "https://stream.mux.com/pb_abc123.m3u8?token=h.p.s")
        // A token is encoded, and only ever in the query
        let url = StreamURL.of(playbackId: "pb_abc123", token: "a+b/c=d&e f")
        #expect(url.absoluteString == "https://stream.mux.com/pb_abc123.m3u8?token=a%2Bb%2Fc%3Dd%26e%20f")
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(parts.path == "/pb_abc123.m3u8")
        #expect(parts.queryItems == [URLQueryItem(name: "token", value: "a+b/c=d&e f")])
    }

    // MARK: Stale answers

    @Test func closingWhileTheClassIsGrantedPlaysNothing() async throws {
        let (model, _, _) = try await makePlayer("c-bi-1")
        FixtureAPI.hold("/api/play/c-bi-1")
        let play = Task { await model.play() }
        try await until { grants("c-bi-1").count == 1 }
        model.close()
        FixtureAPI.release("/api/play/c-bi-1")
        await play.value
        #expect(model.video.player == nil)
        #expect(model.watching == .none)
        #expect(model.screen == .before)
    }

    @Test func closingWhileTheTVLoadsLeavesNothingPlayingHere() async throws {
        let cast = FixtureCast()
        cast.connect("Living room")
        let (model, _, _) = try await makePlayer("c-bi-1", cast: cast)
        await model.play()
        model.playerStatus(.playing)
        cast.holdLoads = true
        model.playOnTv()
        try await until { cast.loads.count == 1 }
        model.close()
        cast.finishLoad()
        try await until { model.watching == .tv }
        // The class is on the TV; the member stays on the class page and nothing plays here
        #expect(model.screen == .before)
        #expect(model.video.player?.rate == 0)
    }

    // MARK: Continue

    @Test func theClassPageCarriesOnFromASavedPlaceOrStartsFromTheBeginning() async throws {
        let (finished, _, _) = try await makePlayer("c-strength-1")
        #expect(!finished.canContinue)
        let (fresh, _, _) = try await makePlayer("c-bi-2")
        #expect(!fresh.canContinue)

        let (model, _, _) = try await makePlayer("c-bi-1")
        #expect(model.canContinue)
        await model.playFromStart()
        #expect(model.resumeMs == 0)
        #expect(model.startAt == 0)
        #expect(model.screen == .room)
        #expect(model.watching == .local)
        #expect(grants("c-bi-1").count == 1)
        #expect(!model.canContinue)
    }

    // MARK: Choose a TV

    @Test func chooseATVOffersChromecastWithNoTVsFoundAndStartsLookingWhenItOpens() async throws {
        let cast = FixtureCast()
        let (model, _, session) = try await makePlayer("c-bi-1", cast: cast)
        let tv = try #require(session.tv)
        #expect(tv.rows(airPlay: false) == [.chromecast])
        #expect(tv.rows(airPlay: true) == [.airPlay, .chromecast])
        tv.choosing()
        #expect(cast.discoveries == 1)
        // No TV connected: Google's picker, which keeps looking
        model.playOnTv()
        #expect(cast.chosen == 1)
        #expect(grants("c-bi-1").isEmpty)
        cast.connect("Living room")
        try await until { model.watching == .tv }
        #expect(tv.rows(airPlay: true) == [.airPlay, .playOn("Living room")])

        // A build without our receiver's app ID
        let without = Session.fixture(.member, token: "tok")
        #expect(without.tv?.rows(airPlay: true) == [.airPlay])
        #expect(without.tv?.rows(airPlay: false) == [])
    }

    // MARK: The remote and the bar

    @Test func theRemotePlaysPausesAndSkipsOnlyTheClassThisPhonePutOnTheTV() async throws {
        let cast = FixtureCast()
        let (model, _, session) = try await makePlayer("c-bi-1", cast: cast)
        model.playOnTv()
        cast.connect("Living room")
        try await until { model.watching == .tv }
        let tv = try #require(session.tv)
        #expect(tv.classId == "c-bi-1")
        #expect(tv.title == "Morning flow")
        #expect(tv.tvName == "Living room")
        #expect(tv.playing)

        tv.togglePlay()
        #expect(!tv.playing)
        tv.togglePlay()
        #expect(tv.playing)
        cast.send(.position(800_000))
        #expect(tv.positionMs == 800_000)
        tv.skip(-15_000)
        tv.skip(15_000)
        #expect(cast.sent == [
            .init(control: .pause, media: "play.c-bi-1"), .init(control: .play, media: "play.c-bi-1"),
            .init(control: .seek(785_000), media: "play.c-bi-1"), .init(control: .seek(800_000), media: "play.c-bi-1"),
        ])

        // Another phone puts its own class on: nothing more goes to the TV
        cast.otherSenderLoads("play.someone-else")
        tv.togglePlay()
        tv.skip(15_000)
        #expect(cast.sent.count == 4)
        #expect(cast.receiving == "play.someone-else")
    }

    @Test func theTVVolumeSetsTheReceiversVolumeOnlyForOurClass() async throws {
        let cast = FixtureCast()
        let (model, _, session) = try await makePlayer("c-bi-1", cast: cast)
        model.playOnTv()
        cast.connect("Living room")
        try await until { model.watching == .tv }
        let tv = try #require(session.tv)
        #expect(tv.volume == 0.5)
        tv.setVolume(0.3)
        #expect(cast.sent == [.init(control: .volume(0.3), media: "play.c-bi-1")])
        #expect(cast.volume == 0.3)
        #expect(tv.volume == 0.3)

        cast.otherSenderLoads("play.someone-else")
        tv.setVolume(0.8)
        #expect(cast.sent.count == 1)
        #expect(cast.volume == 0.3)
    }

    @Test func theBarOpensTheClassOnTheTVWithItsRemote() async throws {
        let cast = FixtureCast()
        let (first, _, session) = try await makePlayer("c-bi-1", cast: cast)
        first.playOnTv()
        cast.connect("Living room")
        try await until { first.watching == .tv }
        let tv = try #require(session.tv)
        #expect(tv.classId == "c-bi-1")
        #expect(tv.covering.isEmpty)

        // The bar opens a new page for the class, which follows the TV
        let opened = PlayerModel(classId: "c-bi-1", session: session)
        opened.follow()
        #expect(opened.watching == .tv)
        #expect(first.watching == .none)
        // The page with the remote hides the bar
        tv.cover(opened, true)
        #expect(!tv.covering.isEmpty)
        tv.cover(opened, false)
        #expect(tv.covering.isEmpty)
        // Another class's page does not follow it
        let other = PlayerModel(classId: "c-bi-2", session: session)
        other.follow()
        #expect(other.watching == .none)

        opened.stopTv()
        #expect(cast.stops == 1)
        #expect(tv.classId == nil)
        #expect(opened.watching == .none)
    }

    @Test func aClassLoadedWhileTheBarOpensTheClassBeforeTakesTheBarAndTheRemote() async throws {
        let cast = FixtureCast()
        let (before, _, session) = try await makePlayer("c-strength-1", cast: cast)
        before.playOnTv()
        cast.connect("Living room")
        try await until { before.watching == .tv }
        let tv = try #require(session.tv)
        // Morning flow goes to the TV; its load is still out
        let next = PlayerModel(classId: "c-bi-1", session: session)
        next.title = "Morning flow"
        cast.holdLoads = true
        next.playOnTv()
        try await until { cast.loads.count == 2 }
        // The bar, still on the class before, opens its page
        let opened = PlayerModel(classId: "c-strength-1", session: session)
        opened.follow()
        #expect(opened.watching == .tv)
        let place = opened.resumeMs
        // The TV's word on the class before arrives while the load is out
        cast.send(.position(900_000))
        #expect(opened.resumeMs == place)

        cast.finishLoad()
        try await until { tv.classId == "c-bi-1" }
        #expect(tv.title == "Morning flow")
        #expect(opened.watching == .none)
        tv.togglePlay()
        #expect(cast.sent == [.init(control: .pause, media: "play.c-bi-1")])
        cast.send(.position(1_000_000))
        #expect(tv.positionMs == 1_000_000)
        #expect(opened.resumeMs == place)
    }

    @Test func anotherPhoneTakingTheTVSaysSoAndLeavesItAlone() async throws {
        let cast = FixtureCast()
        let (model, _, session) = try await makePlayer("c-bi-1", cast: cast)
        model.playOnTv()
        cast.connect("Living room")
        try await until { model.watching == .tv }
        cast.otherSenderTakesOver("play.someone-else")
        #expect(model.error == "The TV is playing something else.")
        #expect(model.watching == .none)
        #expect(model.screen == .before)
        #expect(session.tv?.classId == nil)
        #expect(cast.detaches == 1)
        #expect(cast.stops == 0)
        #expect(cast.receiving == "play.someone-else")
    }

    // MARK: One sign-in's TV

    private func onTv(_ classId: String, _ session: Session, _ cast: FixtureCast) async throws -> PlayerModel {
        let model = PlayerModel(classId: classId, session: session)
        model.title = FixtureAPI.classes.first { $0.id == classId }?.title ?? ""
        model.playOnTv()
        try await until { model.watching == .tv }
        return model
    }

    /// Nothing of a class an earlier sign-in left on the TV reaches this one: no bar, no remote, no command, no dialog.
    private func expectNothingInherited(_ session: Session, _ cast: FixtureCast, playing media: String) throws {
        let tv = try #require(session.tv)
        #expect(tv.classId == nil)
        #expect(tv.rows(airPlay: false) == [.playOn("Living room")])
        let page = PlayerModel(classId: "c-bi-1", session: session)
        page.follow()
        #expect(page.watching == .none)
        tv.togglePlay()
        tv.skip(15_000)
        tv.setVolume(0.1)
        tv.stop()
        #expect(cast.sent.isEmpty)
        #expect(cast.stops == 0)
        #expect(cast.chosen == 0)
        #expect(cast.receiving == media)
    }

    /// Choosing "Play on Living room" loads this member's class with their own grant, without Google's dialog.
    private func expectOneLoad(_ session: Session, _ cast: FixtureCast, token: String) async throws {
        let before = cast.loads.count
        let page = try await onTv("c-bi-2", session, cast)
        #expect(page.watching == .tv)
        #expect(cast.chosen == 0)
        #expect(cast.loads.count == before + 1)
        #expect(cast.loads.last?.contentID == "play.c-bi-2")
        #expect(grants("c-bi-2").map(\.authorization) == ["Bearer \(token)"])
        #expect(session.tv?.classId == "c-bi-2")
    }

    @Test func memberBGetsNothingOfTheClassMemberALeftOnTheTV() async throws {
        let cast = FixtureCast()
        let session = Session.fixture(.member, token: "tok-a", cast: cast)
        cast.connect("Living room")
        let a = try await onTv("c-bi-1", session, cast)
        let first = try #require(session.tv)
        session.signedOut()
        // The TV is let go, never stopped
        #expect(session.tv == nil)
        #expect(cast.detaches == 1)
        #expect(cast.stops == 0)
        #expect(cast.device == "Living room")
        #expect(a.watching == .none)

        try session.tokens.write("tok-b")
        session.didSignIn()
        #expect(session.tv?.generation != first.generation)
        try expectNothingInherited(session, cast, playing: "play.c-bi-1")
        try await expectOneLoad(session, cast, token: "tok-b")
    }

    @Test func aLateAnswerToMemberAsLoadDoesNothingForMemberB() async throws {
        let cast = FixtureCast()
        let session = Session.fixture(.member, token: "tok-a", cast: cast)
        cast.connect("Living room")
        let a = PlayerModel(classId: "c-bi-1", session: session)
        a.title = "Morning flow"
        cast.holdLoads = true
        a.playOnTv()
        try await until { cast.loads.count == 1 }
        session.signedOut()
        try session.tokens.write("tok-b")
        session.didSignIn()

        // A's load completes after B signed in, and the TV reports on it
        cast.holdLoads = false
        cast.finishLoad()
        try await until { !a.busy }
        cast.send(.position(900_000))
        cast.send(.playing(false))
        cast.send(.finished)
        #expect(a.watching == .none)
        #expect(session.tv?.positionMs == 0)
        try expectNothingInherited(session, cast, playing: "play.c-bi-1")
        try await expectOneLoad(session, cast, token: "tok-b")
    }

    /// The sign-in is revoked: signed out, the TV let go without stopping, and no command reaches it.
    private func expectRevoked(_ session: Session, _ cast: FixtureCast, _ tv: CastSession, _ page: PlayerModel) async throws {
        try await until { !session.signedIn }
        #expect(session.tv == nil)
        #expect(page.watching == .none)
        #expect(cast.detaches == 1)
        #expect(cast.stops == 0)
        tv.togglePlay()
        tv.skip(15_000)
        tv.setVolume(0.1)
        tv.stop()
        #expect(cast.sent.isEmpty)
        #expect(cast.stops == 0)
        #expect(cast.receiving == "play.c-bi-1")
    }

    @Test func aRevokedAnswerToTodaysSavedPlaceSignsOutAndLetsTheTVGo() async throws {
        let cast = FixtureCast()
        let session = Session.fixture(.member, token: "tok", cast: cast)
        cast.connect("Living room")
        let page = try await onTv("c-bi-1", session, cast)
        let tv = try #require(session.tv)
        // Today shows the class without its saved place, and asks nothing more of the account
        FixtureAPI.revoke("/api/progress/c-bi-1")
        await TodayModel().load(session)
        try await expectRevoked(session, cast, tv, page)
    }

    @Test func aRevokedAnswerToTheTVsCastStartSignsOutAndLetsTheTVGo() async throws {
        let cast = FixtureCast()
        let session = Session.fixture(.member, token: "tok", cast: cast)
        cast.connect("Living room")
        FixtureAPI.revoke("/api/events")
        let tv = try #require(session.tv)
        let page = PlayerModel(classId: "c-bi-1", session: session)
        page.title = "Morning flow"
        // The page may be on the TV and let go again between two looks, so the sign-out is what is waited for
        page.playOnTv()
        try await expectRevoked(session, cast, tv, page)
        #expect(cast.loads.count == 1)
    }

    @Test func aRevokedAnswerForAnEarlierSignInLeavesTheNewOneSignedIn() async throws {
        let cast = FixtureCast()
        let session = Session.fixture(.member, token: "tok-a", cast: cast)
        FixtureAPI.revoke("/api/progress/c-bi-1")
        FixtureAPI.hold("/api/progress/c-bi-1")
        let today = Task { await TodayModel().load(session) }
        try await until { FixtureAPI.requests.contains { $0.path == "/api/progress/c-bi-1" } }
        try session.tokens.write("tok-b")
        session.didSignIn()
        let tv = session.tv
        FixtureAPI.release("/api/progress/c-bi-1")
        await today.value
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.signedIn)
        #expect(session.tv === tv)
        #expect(session.tokens.read() == "tok-b")
    }

    @Test func aColdLaunchWithAStoredTokenTakesNoControlOfTheTV() async throws {
        let cast = FixtureCast()
        // Google's SDK joins the session from before, with a class still playing on the TV
        cast.resume("Living room", playing: "play.c-bi-1")
        let session = Session.fixture(.member, token: "tok", cast: cast)
        let tv = try #require(session.tv)
        #expect(cast.owner === tv)
        try expectNothingInherited(session, cast, playing: "play.c-bi-1")
        try await expectOneLoad(session, cast, token: "tok")
    }

    @Test func aRevokedSessionLetsTheTVGoWithoutStoppingIt() async throws {
        let cast = FixtureCast()
        let session = Session.fixture(.member, token: "tok", cast: cast)
        cast.connect("Living room")
        let page = try await onTv("c-bi-1", session, cast)
        FixtureAPI.revoke("/api/practice")
        var failure: (any Error)?
        do {
            _ = try await session.api.practice()
        } catch {
            failure = error
        }
        _ = session.line(for: try #require(failure), otherwise: Lines.generic)
        #expect(!session.signedIn)
        #expect(session.tv == nil)
        #expect(page.watching == .none)
        #expect(cast.detaches == 1)
        #expect(cast.stops == 0)
        #expect(cast.device == "Living room")
        #expect(cast.receiving == "play.c-bi-1")
    }

    @Test func deletingTheAccountLetsTheTVGoWithoutStoppingIt() async throws {
        let cast = FixtureCast()
        let session = Session.fixture(.member, token: "tok", cast: cast)
        cast.connect("Living room")
        let page = try await onTv("c-bi-1", session, cast)
        session.accountDeleted(emailed: false)
        #expect(session.tv == nil)
        #expect(page.watching == .none)
        #expect(cast.detaches == 1)
        #expect(cast.stops == 0)
        #expect(cast.device == "Living room")
        #expect(cast.receiving == "play.c-bi-1")
    }

    // MARK: AirPlay

    private func makeAirPlayPlayer(_ airPlay: FixtureAirPlay) async throws -> (PlayerModel, TestClock) {
        let session = Session.fixture(.member, token: "tok", airPlay: airPlay)
        let clock = TestClock()
        let model = PlayerModel(classId: "c-bi-1", session: session, now: { clock.ms },
                                schedule: { _, tick in
                                    clock.ticks.append(tick)
                                    return {}
                                })
        model.title = "Morning flow"
        model.restore(try await session.api.progress(classId: "c-bi-1"))
        return (model, clock)
    }

    /// The class plays on the AirPlay TV: granted only once the check clip showed there, started only once its own
    /// player shows there, paused and muted until then, and reported as any play here is.
    private func expectStartedOnAirPlay(_ model: PlayerModel, _ clock: TestClock, _ airPlay: FixtureAirPlay) async throws {
        #expect(airPlay.preflights == 1)
        #expect(airPlay.playRequestsAtPreflight == 0)
        #expect(grants("c-bi-1").count == 1)
        #expect(json(grants("c-bi-1").first) == [:] as NSDictionary)
        #expect(airPlay.mutedWhenChecked == true)
        #expect(airPlay.rateWhenChecked == 0)
        #expect(model.watching == .local)
        #expect(model.screen == .room)
        #expect(model.startAt == 754_000)
        // Silent until the stream is ready and still shows on the TV
        #expect(model.video.player?.isMuted == true)
        model.ready()
        #expect(model.startAt == nil)
        #expect(model.video.player?.isMuted == false)
        try await until { castStarts().count == 1 }
        #expect(castStarts().first == ["name": "cast_start", "props": ["class_id": "c-bi-1", "target": "airplay"]] as NSDictionary)
        model.playerStatus(.playing)
        clock.ms += 15_000
        clock.tick()
        try await until { reports("c-bi-1").count == 1 }
    }

    /// Nothing plays here or on the TV, and nothing reports
    private func expectSilent(_ model: PlayerModel, grants count: Int) async throws {
        #expect(grants("c-bi-1").count == count)
        #expect(model.watching == .none)
        #expect(model.screen == .before)
        #expect(model.video.player?.currentItem == nil)
        #expect((model.video.player?.rate ?? 0) == 0)
        try await Task.sleep(for: .milliseconds(300))
        #expect(reports("c-bi-1").isEmpty)
        #expect(castStarts().isEmpty)
    }

    @Test func airPlayChosenInThePickerStartsOnTheTVWithoutPlayingHereFirst() async throws {
        let airPlay = FixtureAirPlay()
        let (model, clock) = try await makeAirPlayPlayer(airPlay)
        #expect(await model.playOnAirPlay())
        try await expectStartedOnAirPlay(model, clock, airPlay)
    }

    @Test func playOnTVGoesStraightToAnAirPlayTVAlreadyChosen() async throws {
        let airPlay = FixtureAirPlay()
        airPlay.audioRoute = true
        let (model, clock) = try await makeAirPlayPlayer(airPlay)
        // No Choose a TV sheet
        #expect(await model.chooseTv() == false)
        try await expectStartedOnAirPlay(model, clock, airPlay)
    }

    @Test func aCancelledAirPlayPickerAsksNothingOfTheAPI() async throws {
        let airPlay = FixtureAirPlay()
        airPlay.clipShows = false
        let (model, _) = try await makeAirPlayPlayer(airPlay)
        #expect(await model.playOnAirPlay() == false)
        #expect(airPlay.preflights == 1)
        #expect(model.video.player == nil)
        try await expectSilent(model, grants: 0)
    }

    @Test func anAirPlaySpeakerLeavesThePhoneSilentAndOffersTheTVs() async throws {
        let airPlay = FixtureAirPlay()
        // The audio route says AirPlay, but it is a speaker: the clip never shows
        airPlay.audioRoute = true
        airPlay.clipShows = false
        let (model, _) = try await makeAirPlayPlayer(airPlay)
        #expect(await model.chooseTv())
        #expect(model.video.player == nil)
        try await expectSilent(model, grants: 0)
    }

    @Test func aClassPlayerThatNeverShowsOnTheTVIsDropped() async throws {
        let airPlay = FixtureAirPlay()
        airPlay.audioRoute = true
        airPlay.classShows = false
        let (model, _) = try await makeAirPlayPlayer(airPlay)
        #expect(await model.chooseTv())
        #expect(airPlay.audioRoute)
        #expect(airPlay.preflights == 1)
        #expect(airPlay.mutedWhenChecked == true)
        #expect(airPlay.rateWhenChecked == 0)
        try await expectSilent(model, grants: 1)
    }

    @Test func anAirPlayRouteThatDropsBeforeTheStreamIsReadyLeavesThePhoneSilent() async throws {
        let airPlay = FixtureAirPlay()
        let (model, _) = try await makeAirPlayPlayer(airPlay)
        #expect(await model.playOnAirPlay())
        // The class showed on the TV, then the TV went before its stream was ready
        airPlay.classShows = false
        model.ready()
        #expect(model.watching == .none)
        #expect(model.screen == .before)
        #expect(model.error == nil)
        #expect(model.video.player?.currentItem == nil)
        #expect((model.video.player?.rate ?? 0) == 0)
        try await Task.sleep(for: .milliseconds(300))
        #expect(reports("c-bi-1").isEmpty)
    }

    @Test func theAirPlayCheckRunsWithThePlayersAudioCategory() async throws {
        try AVAudioSession.sharedInstance().setCategory(.ambient)
        let airPlay = FixtureAirPlay()
        airPlay.clipShows = false
        let (model, _) = try await makeAirPlayPlayer(airPlay)
        _ = await model.playOnAirPlay()
        #expect(airPlay.categoryWhenChecked == .playback)
    }

    @Test func aCheckClipLeftHalfWrittenIsNeverUsed() async throws {
        let stale = FileManager.default.temporaryDirectory.appendingPathComponent("airplay-check.mov")
        try Data("not a video".utf8).write(to: stale)
        defer { try? FileManager.default.removeItem(at: stale) }
        let url = try #require(await BlackClip.url())
        defer { try? FileManager.default.removeItem(at: url) }
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)
        #expect(tracks.count == 1)
    }

    @Test func theAirPlayCheckLeavesNoClipBehind() async throws {
        let temp = FileManager.default.temporaryDirectory
        let clips = { (try? FileManager.default.contentsOfDirectory(atPath: temp.path))?.filter { $0.hasPrefix("airplay-check") } ?? [] }
        for name in clips() { try? FileManager.default.removeItem(at: temp.appendingPathComponent(name)) }
        // The simulator has no AirPlay TV: the check waits, then says no
        #expect(await SystemAirPlay().preflight() == false)
        #expect(clips().isEmpty)
    }

    @Test func theAirPlayCheckClipIsATinyBlackVideoMadeOnThePhone() async throws {
        let url = try #require(await BlackClip.url())
        #expect(url.isFileURL)
        let size = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
        #expect(size < 20_000)
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)
        #expect(tracks.count == 1)
    }
}
