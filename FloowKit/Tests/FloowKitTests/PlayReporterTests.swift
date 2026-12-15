import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import FloowKit

/// Records every report sent and answers each with the next scripted error, or success once they run out.
private final class FakeServer: @unchecked Sendable {
    private let lock = NSLock()
    private var outcomes: [(any Error)?] = []
    private var received: [PlayReport] = []

    func fail(with errors: (any Error)?...) { lock.withLock { outcomes += errors } }
    var sent: [PlayReport] { lock.withLock { received } }

    func receive(_ report: PlayReport) throws {
        let error: (any Error)? = lock.withLock {
            received.append(report)
            return outcomes.isEmpty ? nil : outcomes.removeFirst()
        }
        if let error { throw error }
    }
}

@MainActor private final class Player {
    var clock = 0
    var position = 0
    var interval: Duration?
    var tick: (@MainActor @Sendable () -> Void)?
    var cancelled = false
    let server = FakeServer()
    var reporter: PlayReporter!

    init(firstSeq: Int = 0) {
        let server = server
        reporter = PlayReporter(
            firstSeq: firstSeq,
            position: { [unowned self] in position },
            send: { try server.receive($0) },
            now: { [unowned self] in clock },
            schedule: { [unowned self] interval, tick in
                self.interval = interval
                self.tick = tick
                return { [unowned self] in cancelled = true }
            })
    }

    func at(_ ms: Int, position: Int? = nil) {
        clock = ms
        if let position { self.position = position }
    }

    func fire() { tick?() }

    func sent() async -> [PlayReport] {
        await reporter.idle()
        return server.sent
    }
}

private func report(_ seq: Int, _ position: Int, _ played: Int, final: Bool? = nil) -> PlayReport {
    PlayReport(seq: seq, positionMs: position, playedMsDelta: played, final: final)
}

@MainActor @Suite struct PlayReporterTests {
    @Test func reportsEvery15SecondsWhenThePositionMoved() async {
        let p = Player()
        #expect(p.interval == .seconds(15))
        p.reporter.playing()
        p.at(15_000, position: 15_000)
        p.fire()
        #expect(await p.sent() == [report(1, 15_000, 15_000)])

        p.fire()
        #expect(await p.sent().count == 1)

        p.at(30_000, position: 29_000)
        p.fire()
        #expect(await p.sent() == [report(1, 15_000, 15_000), report(2, 29_000, 15_000)])
    }

    @Test func playedTimeCountsOnlyBetweenPlayingAndWaitingOrPause() async {
        let p = Player()
        p.reporter.playing()
        p.at(2_000)
        p.reporter.waiting()
        p.at(5_000)
        p.reporter.playing()
        p.at(5_500)
        p.reporter.playing()
        p.at(6_000, position: 3_000)
        p.reporter.paused()
        #expect(await p.sent() == [report(1, 3_000, 3_000)])
    }

    @Test func playedTimeResetsAfterEachReport() async {
        let p = Player()
        p.reporter.playing()
        p.at(4_000, position: 4_000)
        p.fire()
        p.at(10_000, position: 10_000)
        p.reporter.paused()
        p.at(60_000, position: 40_000)
        p.fire()
        #expect(await p.sent() == [report(1, 4_000, 4_000), report(2, 10_000, 6_000), report(3, 40_000, 0)])
    }

    @Test func pauseReportsEvenWhenThePositionHasNotMoved() async {
        let p = Player()
        p.at(0, position: 7_000)
        p.reporter.paused()
        p.reporter.paused()
        #expect(await p.sent() == [report(1, 7_000, 0), report(2, 7_000, 0)])
    }

    @Test func goingToTheBackgroundReportsOnlyWhenThePositionMoved() async {
        let p = Player()
        p.reporter.playing()
        p.at(1_000, position: 1_000)
        p.reporter.enteredBackground()
        p.reporter.enteredBackground()
        p.at(2_000, position: 2_000)
        p.reporter.enteredBackground()
        #expect(await p.sent() == [report(1, 1_000, 1_000), report(2, 2_000, 1_000)])
    }

    @Test func theEndSendsAFinalReportAndStops() async {
        let p = Player()
        p.reporter.playing()
        p.at(9_000, position: 9_000)
        p.reporter.ended()
        #expect(p.cancelled)
        p.at(20_000, position: 20_000)
        p.reporter.playing()
        p.fire()
        p.reporter.paused()
        p.reporter.enteredBackground()
        #expect(await p.sent() == [report(1, 9_000, 9_000, final: true)])
    }

    @Test func aReporterThatTakesOverStartsFromItsFirstSeq() async {
        let p = Player(firstSeq: 1_765_000_000_000)
        p.reporter.paused()
        p.reporter.paused()
        #expect(await p.sent().map(\.seq) == [1_765_000_000_001, 1_765_000_000_002])
    }

    @Test(arguments: [
        APIError(status: 429, code: "rate_limited"), APIError(status: 500, code: nil),
        APIError(status: 503, code: "maintenance"), URLError(.notConnectedToInternet),
    ] as [any Error])
    func failedReportsAreResentWithTheSameSeqBeforeTheNextReport(error: any Error) async {
        let p = Player()
        p.server.fail(with: error)
        p.reporter.playing()
        p.at(5_000, position: 5_000)
        p.reporter.paused()
        #expect(await p.sent() == [report(1, 5_000, 5_000)])

        p.reporter.paused()
        #expect(await p.sent() == [report(1, 5_000, 5_000), report(1, 5_000, 5_000), report(2, 5_000, 0)])

        p.reporter.paused()
        #expect(await p.sent().suffix(1) == [report(3, 5_000, 0)])
    }

    @Test func aReportThatFailsWhileTheNextIsQueuedGoesWithIt() async {
        let p = Player()
        p.server.fail(with: URLError(.notConnectedToInternet))
        p.reporter.playing()
        p.at(5_000, position: 5_000)
        p.reporter.paused()
        // Queued while the first is still out, as a Close flushes and stops at once
        p.reporter.paused()
        p.reporter.stop()
        #expect(await p.sent() == [report(1, 5_000, 5_000), report(1, 5_000, 5_000), report(2, 5_000, 0)])
    }

    @Test(arguments: [400, 404, 415])
    func otherRefusalsAreNotResent(status: Int) async {
        let p = Player()
        p.server.fail(with: APIError(status: status, code: nil))
        p.reporter.paused()
        p.reporter.paused()
        #expect(await p.sent().map(\.seq) == [1, 2])
        #expect(!p.cancelled)
    }

    @Test(arguments: [401, 403])
    func unauthorisedStopsTheReporter(status: Int) async {
        let p = Player()
        p.server.fail(with: APIError(status: status, code: "credential_invalid"))
        p.reporter.paused()
        #expect(await p.sent().count == 1)
        #expect(p.cancelled)
        p.at(30_000, position: 30_000)
        p.fire()
        p.reporter.paused()
        p.reporter.ended()
        #expect(await p.sent().count == 1)
    }

    @Test func stopEndsReporting() async {
        let p = Player()
        p.reporter.playing()
        p.reporter.stop()
        #expect(p.cancelled)
        p.at(30_000, position: 30_000)
        p.fire()
        p.reporter.paused()
        p.reporter.enteredBackground()
        p.reporter.ended()
        #expect(await p.sent().isEmpty)
    }
}
