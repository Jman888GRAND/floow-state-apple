import FloowKit
import Foundation

// The website's wording, so a class or a membership reads the same in the app.

extension ClassType {
    var label: String? {
        switch self {
        case .bodyIntelligence: return "Body Intelligence"
        case .strength: return "Strength"
        case .breathwork: return "Breathwork"
        case .sound: return "Sound"
        case .unknown: return nil
        }
    }
}

enum Format {
    /// "30 min", as the website writes a class length.
    static func minutes(_ seconds: Int?) -> String? {
        guard let seconds, seconds > 0 else { return nil }
        return "\(max(1, Int((Double(seconds) / 60).rounded()))) min"
    }

    /// "12:34", or "1:02:03" past an hour
    static func clock(_ ms: Int) -> String {
        let s = max(0, ms / 1000)
        let (h, m, r) = (s / 3600, s % 3600 / 60, s % 60)
        let mmss = String(format: "%02d:%02d", m, r)
        return h > 0 ? "\(h):\(mmss)" : mmss
    }

    static func kit(_ kit: String?) -> String {
        kit ?? "No equipment"
    }

    /// The one-line class info: length, body area, equipment, always in that order.
    static func meta(_ item: ClassSummary) -> String {
        [minutes(item.durationS), item.bodyArea, kit(item.kit)]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    private static let fullMonths = ["January", "February", "March", "April", "May", "June", "July", "August",
                                     "September", "October", "November", "December"]

    private static func moment(_ ms: Int) -> Date {
        Date(timeIntervalSince1970: Double(ms) / 1000)
    }

    /// "2 Dec 2026", in the member's own time zone.
    static func date(_ ms: Int) -> String {
        let c = Calendar.current.dateComponents([.day, .month, .year], from: moment(ms))
        return "\(c.day ?? 1) \(months[(c.month ?? 1) - 1]) \(c.year ?? 1970)"
    }

    // Membership dates are Melbourne time, as the API writes them.
    private static func melbourne(_ ms: Int) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Melbourne") ?? .current
        return calendar.dateComponents([.day, .month], from: moment(ms))
    }

    /// "1 March"
    static func shortDate(_ ms: Int) -> String {
        let c = melbourne(ms)
        return "\(c.day ?? 1) \(fullMonths[(c.month ?? 1) - 1])"
    }

    /// The filter sheet's button: "Show 3 classes", "Show 1 class".
    static func showClasses(_ count: Int) -> String {
        count == 1 ? "Show 1 class" : "Show \(count) classes"
    }

    /// Which account is signed in, for someone without a membership who may have used another email.
    static func signedInAs(_ me: Me) -> String {
        me.email.map { "You are signed in as \($0)." } ?? "You are signed in with Apple."
    }

    /// The account's email address, and whether it is confirmed.
    static func email(_ me: Me) -> String {
        guard let email = me.email else { return "No email address on this account" }
        return me.emailVerified ? email : "\(email), not confirmed"
    }

    /// The membership in the website's words, leaving out every line about money: the app is a reader app.
    static func membership(_ sub: Subscription?, now: Int) -> [String] {
        let historyKept = "Your class history is kept if you come back."
        let ended = ["Your membership has ended.", historyKept]
        let keepWatching = { (until: Int) in "You can keep watching until \(shortDate(until))." }
        guard let sub else { return ["You are not a member yet."] }
        switch sub.status {
        case .comp:
            return ["Complimentary membership."]
        case .trialing, .active:
            return ["Your membership is active."]
        case .pastDue, .unpaid:
            let grace = sub.graceUntil.flatMap { $0 > now ? keepWatching($0) : nil }
            return ["There's a problem with your membership. Check your email."] + (grace.map { [$0] } ?? [])
        case .pauseScheduled:
            guard let from = sub.pauseStartsAt, let to = sub.pauseResumesAt else { return ["Your membership is active."] }
            return ["\(keepWatching(from)) Then your membership is paused until \(shortDate(to))."]
        case .paused:
            return ["Your membership is paused until \(shortDate(sub.pauseResumesAt ?? now))."]
        case .cancelled:
            // The API's order: the grace period after a failed renewal, then the paid time, then a trial
            guard let until = sub.graceUntil ?? sub.paidThrough ?? sub.trialEndsAt, until > now else { return [historyKept] }
            return [keepWatching(until), historyKept]
        case .disputed:
            guard let paid = sub.paidThrough, now < paid else { return ended }
            return [keepWatching(paid)]
        case .ended, .refunded, .unknown:
            return ended
        }
    }
}

/// The class library's four filters, as the website has them. Options within a filter widen the list; filters
/// narrow it.
enum FilterGroup: String, CaseIterable, Identifiable {
    case length, area, kit, type

    var id: Self { self }

    var name: String {
        switch self {
        case .length: return "Length"
        case .area: return "Body area"
        case .kit: return "Equipment"
        case .type: return "Class type"
        }
    }

    private static let lengths = ["Under 20 min", "20 to 30 min", "Over 30 min"]

    func value(_ item: ClassSummary) -> String? {
        switch self {
        case .length:
            guard let seconds = item.durationS else { return nil }
            let m = Int((Double(seconds) / 60).rounded())
            return Self.lengths[m < 20 ? 0 : m <= 30 ? 1 : 2]
        case .area: return item.bodyArea
        case .kit: return Format.kit(item.kit)
        case .type: return item.type.label
        }
    }

    func options(in classes: [ClassSummary]) -> [String] {
        if self == .type {
            return ClassType.allCases.filter { $0 != .unknown }.compactMap(\.label)
        }
        let present = Set(classes.compactMap(value).filter { !$0.isEmpty })
        return self == .length ? Self.lengths.filter(present.contains) : present.sorted()
    }
}

struct Filters {
    struct Tag: Hashable {
        let group: FilterGroup
        let value: String
    }

    var picked: [FilterGroup: Set<String>] = [:]

    func matches(_ item: ClassSummary) -> Bool {
        picked.allSatisfy { group, values in values.isEmpty || values.contains(group.value(item) ?? "") }
    }

    /// The chosen options, in the order the filters list them.
    func tags(in classes: [ClassSummary]) -> [Tag] {
        FilterGroup.allCases.flatMap { group in
            group.options(in: classes).filter { picked[group]?.contains($0) == true }.map { Tag(group: group, value: $0) }
        }
    }

    mutating func toggle(_ group: FilterGroup, _ value: String) {
        if picked[group, default: []].contains(value) {
            picked[group, default: []].remove(value)
        } else {
            picked[group, default: []].insert(value)
        }
    }
}
