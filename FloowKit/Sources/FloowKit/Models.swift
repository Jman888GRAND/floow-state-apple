import Foundation

// The API's JSON shapes, written by hand from Schema/api-schema.json and checked against it by
// SchemaConformanceTests. Times are integer milliseconds since the epoch. A property is optional when the
// schema does not require it or allows null.

// MARK: Enums

/// An enum the API sends back. A value added on the server after this app shipped decodes as `unknown`
/// rather than failing the whole response.
public protocol UnknownCatching: RawRepresentable<String>, Decodable {
    static var unknown: Self { get }
}

extension UnknownCatching {
    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public enum ClassType: String, Codable, CaseIterable, Sendable, UnknownCatching {
    case bodyIntelligence = "body_intelligence"
    case strength
    case breathwork
    case sound
    case unknown
}

public enum ClientKind: String, Codable, CaseIterable, Sendable {
    case web
    case tvWeb = "tv_web"
    case ios
    case tvos
}

public enum DeviceClient: String, Codable, CaseIterable, Sendable, UnknownCatching {
    case web
    case tvWeb = "tv_web"
    case ios
    case tvos
    case unknown
}

public enum TVClient: String, Codable, CaseIterable, Sendable, UnknownCatching {
    case tvos
    case tvWeb = "tv_web"
    case unknown
}

public enum CastTarget: String, Codable, CaseIterable, Sendable {
    case chromecast
    case airplay
}

public enum EndScreenChoice: String, Codable, CaseIterable, Sendable {
    case next
    case done
}

public enum MemberStatus: String, Codable, CaseIterable, Sendable, UnknownCatching {
    case active
    case deleting
    case unknown
}

public enum SubscriptionStatus: String, Codable, CaseIterable, Sendable, UnknownCatching {
    case trialing
    case active
    case pastDue = "past_due"
    case unpaid
    case pauseScheduled = "pause_scheduled"
    case paused
    case cancelled
    case ended
    case refunded
    case disputed
    case comp
    case unknown
}

public enum Plan: String, Codable, CaseIterable, Sendable, UnknownCatching {
    case monthly
    case yearly
    case unknown
}

public enum Currency: String, Codable, CaseIterable, Sendable, UnknownCatching {
    case aud = "AUD"
    case usd = "USD"
    case unknown
}

public enum AppleProofPurpose: String, Codable, CaseIterable, Sendable {
    case stepUp = "step_up"
    case link
}

public enum DeletingStatus: String, Codable, CaseIterable, Sendable, UnknownCatching {
    case deleting
    case unknown
}

public enum MessageKind: String, Codable, CaseIterable, Sendable {
    case `class`
    case general
}

// MARK: Shapes

public struct ClassSummary: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let type: ClassType
    public let bodyArea: String?
    public let durationS: Int?
    public let kit: String?
    public let publishedAt: Int
    /// Optional on the wire: an API from before class pictures sends none
    public let thumbURL: URL?

    enum CodingKeys: String, CodingKey {
        case id, title, type, kit
        case bodyArea = "body_area"
        case durationS = "duration_s"
        case publishedAt = "published_at"
        case thumbURL = "thumb_url"
    }
}

public struct ClassDetail: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let type: ClassType
    public let bodyArea: String?
    public let durationS: Int?
    public let kit: String?
    public let publishedAt: Int
    public let description: String?
    public let seriesIds: [String]
    /// Optional on the wire: an API from before class pictures sends none
    public let thumbURL: URL?

    enum CodingKeys: String, CodingKey {
        case id, title, type, kit, description
        case bodyArea = "body_area"
        case durationS = "duration_s"
        case publishedAt = "published_at"
        case seriesIds = "series_ids"
        case thumbURL = "thumb_url"
    }
}

public struct Device: Codable, Equatable, Sendable {
    public let id: String
    public let client: DeviceClient
    public let label: String?
    public let createdAt: Int
    public let lastSeenAt: Int
    public let current: Bool

    enum CodingKeys: String, CodingKey {
        case id, client, label, current
        case createdAt = "created_at"
        case lastSeenAt = "last_seen_at"
    }
}

public struct Me: Codable, Equatable, Sendable {
    public let id: String
    public let email: String?
    public let emailVerified: Bool
    public let appleLinked: Bool
    public let status: MemberStatus
    public let isDemo: Bool
    public let access: Bool
    public let subscription: Subscription?

    enum CodingKeys: String, CodingKey {
        case id, email, status, access, subscription
        case emailVerified = "email_verified"
        case appleLinked = "apple_linked"
        case isDemo = "is_demo"
    }
}

public struct Subscription: Codable, Equatable, Sendable {
    public let status: SubscriptionStatus
    public let plan: Plan?
    public let currency: Currency?
    public let amount: Int?
    public let paidThrough: Int?
    public let trialEndsAt: Int?
    public let graceUntil: Int?
    public let pauseStartsAt: Int?
    public let pauseResumesAt: Int?
    public let pendingPlan: Plan?
    public let pendingPlanFrom: Int?
    public let lines: [String]

    enum CodingKeys: String, CodingKey {
        case status, plan, currency, amount, lines
        case paidThrough = "paid_through"
        case trialEndsAt = "trial_ends_at"
        case graceUntil = "grace_until"
        case pauseStartsAt = "pause_starts_at"
        case pauseResumesAt = "pause_resumes_at"
        case pendingPlan = "pending_plan"
        case pendingPlanFrom = "pending_plan_from"
    }
}

public struct AppOpenProps: Codable, Equatable, Sendable {
    public let client: ClientKind

    public init(client: ClientKind) {
        self.client = client
    }
}

public struct CastStartProps: Codable, Equatable, Sendable {
    public let classId: String
    public let target: CastTarget

    public init(classId: String, target: CastTarget) {
        self.classId = classId
        self.target = target
    }

    enum CodingKeys: String, CodingKey {
        case target
        case classId = "class_id"
    }
}

public struct PlaybackErrorProps: Codable, Equatable, Sendable {
    public let classId: String
    public let error: String

    public init(classId: String, error: String) {
        self.classId = classId
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case error
        case classId = "class_id"
    }
}

public struct EndScreenProps: Codable, Equatable, Sendable {
    public let classId: String
    public let choice: EndScreenChoice

    public init(classId: String, choice: EndScreenChoice) {
        self.classId = classId
        self.choice = choice
    }

    enum CodingKeys: String, CodingKey {
        case choice
        case classId = "class_id"
    }
}

// MARK: Shared bodies

/// `{}`: the body of the POST routes that take no fields, and the events response.
public struct EmptyObject: Codable, Equatable, Sendable {
    public init() {}
}

public struct CodeBody: Codable, Equatable, Sendable {
    public let code: String

    public init(code: String) {
        self.code = code
    }
}

public struct UserCodeBody: Codable, Equatable, Sendable {
    public let userCode: String

    public init(userCode: String) {
        self.userCode = userCode
    }

    enum CodingKeys: String, CodingKey {
        case userCode = "user_code"
    }
}

public struct Sent: Codable, Equatable, Sendable {
    public let sent: Bool
}

public struct SignedOut: Codable, Equatable, Sendable {
    public let signedOut: Bool

    enum CodingKeys: String, CodingKey {
        case signedOut = "signed_out"
    }
}

// MARK: Sign-in

public struct CodeRequest: Codable, Equatable, Sendable {
    public let email: String

    public init(email: String) {
        self.email = email
    }
}

public struct CodeVerifyRequest: Codable, Equatable, Sendable {
    public let email: String
    public let code: String
    public let label: String?

    public init(email: String, code: String, label: String? = nil) {
        self.email = email
        self.code = code
        self.label = label
    }
}

public struct CodeSignIn: Codable, Equatable, Sendable {
    public let token: String
    public let member: Me
}

public struct AppleNonceRequest: Codable, Equatable, Sendable {
    public let clientId: String

    public init(clientId: String) {
        self.clientId = clientId
    }

    enum CodingKeys: String, CodingKey {
        case clientId = "client_id"
    }
}

public struct AppleNonce: Codable, Equatable, Sendable {
    public let nonce: String
    public let expiresAt: Int

    enum CodingKeys: String, CodingKey {
        case nonce
        case expiresAt = "expires_at"
    }
}

public struct AppleSignInRequest: Codable, Equatable, Sendable {
    public let clientId: String
    public let identityToken: String
    public let authorizationCode: String
    public let nonce: String

    public init(clientId: String, identityToken: String, authorizationCode: String, nonce: String) {
        self.clientId = clientId
        self.identityToken = identityToken
        self.authorizationCode = authorizationCode
        self.nonce = nonce
    }

    enum CodingKeys: String, CodingKey {
        case nonce
        case clientId = "client_id"
        case identityToken = "identity_token"
        case authorizationCode = "authorization_code"
    }
}

public struct AppleSignIn: Codable, Equatable, Sendable {
    public let token: String
    public let member: Me
    public let created: Bool
}

public struct StepUp: Codable, Equatable, Sendable {
    public let stepUpUntil: Int

    enum CodingKeys: String, CodingKey {
        case stepUpUntil = "step_up_until"
    }
}

public struct SignedOutEverywhere: Codable, Equatable, Sendable {
    public let signedOut: Int

    enum CodingKeys: String, CodingKey {
        case signedOut = "signed_out"
    }
}

// MARK: TV sign-in

public struct TVStart: Codable, Equatable, Sendable {
    public let deviceCode: String
    public let userCode: String
    public let verificationUri: String
    public let expiresIn: Int
    public let interval: Int

    enum CodingKeys: String, CodingKey {
        case interval
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationUri = "verification_uri"
        case expiresIn = "expires_in"
    }
}

public struct TVPollRequest: Codable, Equatable, Sendable {
    public let deviceCode: String

    public init(deviceCode: String) {
        self.deviceCode = deviceCode
    }

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
    }
}

public struct TVPoll: Codable, Equatable, Sendable {
    public let token: String?
    public let member: Me
}

public struct TVLookup: Codable, Equatable, Sendable {
    public let userCode: String
    public let client: TVClient
    public let expiresAt: Int

    enum CodingKeys: String, CodingKey {
        case client
        case userCode = "user_code"
        case expiresAt = "expires_at"
    }
}

public struct TVConfirmed: Codable, Equatable, Sendable {
    public let confirmed: Bool
}

// MARK: Account

public struct AppleProofRequest: Codable, Equatable, Sendable {
    public let purpose: AppleProofPurpose
    public let clientId: String
    public let identityToken: String
    public let authorizationCode: String
    public let nonce: String

    public init(purpose: AppleProofPurpose, clientId: String, identityToken: String, authorizationCode: String, nonce: String) {
        self.purpose = purpose
        self.clientId = clientId
        self.identityToken = identityToken
        self.authorizationCode = authorizationCode
        self.nonce = nonce
    }

    enum CodingKeys: String, CodingKey {
        case purpose, nonce
        case clientId = "client_id"
        case identityToken = "identity_token"
        case authorizationCode = "authorization_code"
    }
}

public struct AppleProof: Codable, Equatable, Sendable {
    public let proofUntil: Int

    enum CodingKeys: String, CodingKey {
        case proofUntil = "proof_until"
    }
}

public struct AppleLinked: Codable, Equatable, Sendable {
    public let linked: Bool
}

public struct DeleteAccountRequest: Codable, Equatable, Sendable {
    public let confirm: Bool?

    public init(confirm: Bool? = nil) {
        self.confirm = confirm
    }
}

public struct DeleteAccountResponse: Codable, Equatable, Sendable {
    public let cancelInstead: CancelInstead?

    enum CodingKeys: String, CodingKey {
        case cancelInstead = "cancel_instead"
    }
}

public struct CancelInstead: Codable, Equatable, Sendable {
    public let until: Int
    public let line: String
}

public struct DeleteAccountAccepted: Codable, Equatable, Sendable {
    public let status: DeletingStatus
}

public struct DevicesResponse: Codable, Equatable, Sendable {
    public let devices: [Device]
}

public struct EmailStartRequest: Codable, Equatable, Sendable {
    public let newEmail: String

    public init(newEmail: String) {
        self.newEmail = newEmail
    }

    enum CodingKeys: String, CodingKey {
        case newEmail = "new_email"
    }
}

public struct EmailConfirmed: Codable, Equatable, Sendable {
    public let email: String
}

// MARK: Library

public struct ClassesQuery: Codable, Equatable, Sendable {
    public let type: ClassType?
    public let bodyArea: String?

    public init(type: ClassType? = nil, bodyArea: String? = nil) {
        self.type = type
        self.bodyArea = bodyArea
    }

    enum CodingKeys: String, CodingKey {
        case type
        case bodyArea = "body_area"
    }
}

public struct ClassesResponse: Codable, Equatable, Sendable {
    public let classes: [ClassSummary]
}

public struct Today: Codable, Equatable, Sendable {
    public let `class`: ClassSummary?
}

public struct SeriesList: Codable, Equatable, Sendable {
    public let series: [Series]
}

public struct Series: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let description: String?
    public let classIds: [String]

    enum CodingKeys: String, CodingKey {
        case id, title, description
        case classIds = "class_ids"
    }
}

public struct Practice: Codable, Equatable, Sendable {
    public let history: [PracticeHistoryItem]
    public let saved: [String]
    public let progress: [ClassProgress]
}

public struct PracticeHistoryItem: Codable, Equatable, Sendable {
    public let playId: String
    public let classId: String
    public let startedAt: Int
    public let playedMs: Int
    public let completed: Bool

    enum CodingKeys: String, CodingKey {
        case completed
        case playId = "play_id"
        case classId = "class_id"
        case startedAt = "started_at"
        case playedMs = "played_ms"
    }
}

public struct ClassProgress: Codable, Equatable, Sendable {
    public let classId: String
    public let positionMs: Int
    /// Optional on the wire: an API from before the flag sends none, which means not known
    public let finished: Bool?

    enum CodingKeys: String, CodingKey {
        case finished
        case classId = "class_id"
        case positionMs = "position_ms"
    }

    /// Whether Play reads Continue: a saved place of a second or more, in a class not finished. An older API sends no
    /// finished flag, and then the saved place alone decides.
    public static func continues(fromMs positionMs: Int?, finished: Bool?) -> Bool {
        finished != true && (positionMs ?? 0) >= 1000
    }
}

public struct Progress: Codable, Equatable, Sendable {
    public let positionMs: Int?
    public let finished: Bool

    enum CodingKeys: String, CodingKey {
        case finished
        case positionMs = "position_ms"
    }
}

public struct Saved: Codable, Equatable, Sendable {
    public let saved: Bool
}

// MARK: Playback

public struct PlayRequest: Codable, Equatable, Sendable {
    public let casting: CastTarget?

    public init(casting: CastTarget? = nil) {
        self.casting = casting
    }
}

public struct PlayGrant: Codable, Equatable, Sendable {
    public let playId: String
    public let playbackId: String
    public let playbackToken: String
    public let reportCredential: String
    public let expiresAt: Int

    enum CodingKeys: String, CodingKey {
        case playId = "play_id"
        case playbackId = "playback_id"
        case playbackToken = "playback_token"
        case reportCredential = "report_credential"
        case expiresAt = "expires_at"
    }
}

public struct PlayReport: Codable, Equatable, Sendable {
    public let seq: Int
    public let positionMs: Int
    public let playedMsDelta: Int
    public let final: Bool?

    public init(seq: Int, positionMs: Int, playedMsDelta: Int, final: Bool? = nil) {
        self.seq = seq
        self.positionMs = positionMs
        self.playedMsDelta = playedMsDelta
        self.final = final
    }

    enum CodingKeys: String, CodingKey {
        case seq, final
        case positionMs = "position_ms"
        case playedMsDelta = "played_ms_delta"
    }
}

public struct PlayReportAccepted: Codable, Equatable, Sendable {
    public let accepted: Bool
}

// MARK: Messages and events

public struct MessageRequest: Codable, Equatable, Sendable {
    public let kind: MessageKind
    public let classId: String?
    public let body: String

    public init(kind: MessageKind, classId: String? = nil, body: String) {
        self.kind = kind
        self.classId = classId
        self.body = body
    }

    enum CodingKeys: String, CodingKey {
        case kind, body
        case classId = "class_id"
    }
}

public struct MessageCreated: Codable, Equatable, Sendable {
    public let id: String
}

/// The `POST /api/events` body: one shape per event name.
public enum Event: Codable, Equatable, Sendable {
    case appOpen(AppOpenProps)
    case castStart(CastStartProps)
    case playbackError(PlaybackErrorProps)
    case endScreen(EndScreenProps)

    public enum Name: String, Codable, CaseIterable, Sendable {
        case appOpen = "app_open"
        case castStart = "cast_start"
        case playbackError = "playback_error"
        case endScreen = "end_screen"
    }

    enum CodingKeys: String, CodingKey {
        case name, props
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Name.self, forKey: .name) {
        case .appOpen: self = .appOpen(try c.decode(AppOpenProps.self, forKey: .props))
        case .castStart: self = .castStart(try c.decode(CastStartProps.self, forKey: .props))
        case .playbackError: self = .playbackError(try c.decode(PlaybackErrorProps.self, forKey: .props))
        case .endScreen: self = .endScreen(try c.decode(EndScreenProps.self, forKey: .props))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .appOpen(let props):
            try c.encode(Name.appOpen, forKey: .name)
            try c.encode(props, forKey: .props)
        case .castStart(let props):
            try c.encode(Name.castStart, forKey: .name)
            try c.encode(props, forKey: .props)
        case .playbackError(let props):
            try c.encode(Name.playbackError, forKey: .name)
            try c.encode(props, forKey: .props)
        case .endScreen(let props):
            try c.encode(Name.endScreen, forKey: .name)
            try c.encode(props, forKey: .props)
        }
    }
}
