import Foundation

/// Reports a play to `POST /api/plays/:playId/report`, as the website does: every 15 s when the position has
/// moved, on pause, on going to the background when the position has moved, and at the end. The player calls
/// the event methods; `send` posts one report and throws what the API or the network answered.
@MainActor
public final class PlayReporter {
    public typealias Send = @Sendable (PlayReport) async throws -> Void

    private let position: @MainActor () -> Int
    private let now: @MainActor () -> Int
    private let send: Send
    private var cancelTick: (@MainActor () -> Void)?

    private var seq: Int
    private var reportedAt = -1        // position in the last report, ms
    private var since: Int?            // clock when playback last started, while playing
    private var played = 0             // ms played since the last report
    private var stopped = false
    // Reports that did not get through. Each goes again, with its own seq, before the next report; the API
    // ignores a seq it already has, so a report that did arrive is never counted twice.
    private var unsent: [PlayReport] = []
    private var last: Task<Void, Never>?

    /// The API keeps the report with the highest seq, so a reporter that takes over a play passes a `firstSeq`
    /// above the one before it (the current time in ms).
    public init(firstSeq: Int = 0,
                position: @escaping @MainActor () -> Int,
                send: @escaping Send,
                now: @escaping @MainActor () -> Int = { Int(Date().timeIntervalSince1970 * 1000) },
                schedule: (Duration, @escaping @MainActor @Sendable () -> Void) -> @MainActor () -> Void = PlayReporter.every) {
        seq = firstSeq
        self.position = position
        self.send = send
        self.now = now
        cancelTick = schedule(.seconds(15)) { [weak self] in
            guard let self, position() != reportedAt else { return }
            report()
        }
    }

    public func playing() {
        if !stopped && since == nil { since = now() }
    }

    public func waiting() {
        stopCounting()
    }

    public func paused() {
        stopCounting()
        report()
    }

    public func enteredBackground() {
        if position() != reportedAt { report() }
    }

    public func ended() {
        stopCounting()
        report(final: true)
        stop()
    }

    public func stop() {
        stopped = true
        cancelTick?()
        cancelTick = nil
    }

    /// Waits until every report handed to `send` so far has been answered.
    func idle() async {
        while let task = last {
            await task.value
            if last == task { last = nil }
        }
    }

    private func settle() {
        guard let start = since else { return }
        let t = now()
        played += t - start
        since = t
    }

    private func stopCounting() {
        settle()
        since = nil
    }

    private func report(final: Bool = false) {
        guard !stopped else { return }
        settle()
        seq += 1
        let body = PlayReport(seq: seq, positionMs: position(), playedMsDelta: played, final: final ? true : nil)
        played = 0
        reportedAt = body.positionMs
        let previous = last
        last = Task {
            // Read once the report before has been answered, so one that failed goes with this one
            await previous?.value
            let batch = unsent + [body]
            unsent = []
            for report in batch { await post(report) }
        }
    }

    private func post(_ report: PlayReport) async {
        do {
            try await send(report)
        } catch let error as APIError {
            if error.status == 401 || error.status == 403 { stop() }
            else if error.status == 429 || error.status >= 500 { unsent.append(report) }
        } catch {
            unsent.append(report)
        }
    }

    nonisolated public static func every(_ interval: Duration, _ tick: @escaping @MainActor @Sendable () -> Void) -> @MainActor () -> Void {
        let task = Task { @MainActor in
            while (try? await Task.sleep(for: interval)) != nil { tick() }
        }
        return { task.cancel() }
    }
}
