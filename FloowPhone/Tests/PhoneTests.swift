import AuthenticationServices
import FloowKit
import Foundation
import Testing
@testable import FloowPhone

// One serialised suite: every test talks to the one stand-in API.
@MainActor @Suite(.serialized)
struct PhoneTests {
    private func body(_ request: FixtureAPI.Request?) -> NSDictionary? {
        request?.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
    }

    // MARK: Sign-in

    @Test func emailCodeSignInStoresTheTokenAndOpensOnToday() async {
        let session = Session.fixture(.member)
        session.place = .account
        let model = SignInModel()
        model.email = " member@example.com "
        await model.sendCode(session)
        #expect(model.step == .code)
        #expect(model.sent == "We sent a code to member@example.com.")
        #expect(!session.signedIn)

        model.code = "123 456"
        await model.verify(session)
        #expect(model.codeError == nil)
        #expect(session.tokens.read() == "tok-member")
        #expect(session.signedIn)
        #expect(session.place == .today)

        let requests = FixtureAPI.requests
        #expect(requests.map(\.path) == ["/api/auth/code/request", "/api/auth/code/verify"])
        #expect(requests.allSatisfy { $0.method == "POST" && $0.client == "ios" && $0.authorization == nil })
        #expect(body(requests.first) == ["email": "member@example.com"] as NSDictionary)
        #expect(body(requests.last) == ["email": "member@example.com", "code": "123456"] as NSDictionary)
    }

    @Test func appleSignInGivesAppleTheAPINonceUnchanged() async {
        let session = Session.fixture(.member)
        let model = SignInModel()
        await model.prepareApple(session)
        let request = ASAuthorizationAppleIDProvider().createRequest()
        model.configure(request)
        #expect(request.nonce == FixtureAPI.appleNonce)
        #expect(request.requestedScopes == [.email])

        await model.signInWithApple(session, AppleCredential(identityToken: "identity.token", authorizationCode: "auth-code"))
        #expect(model.appleError == nil)
        #expect(session.tokens.read() == "tok-apple")
        #expect(session.signedIn)

        let requests = FixtureAPI.requests
        #expect(requests.map(\.path) == ["/api/auth/apple/nonce", "/api/auth/apple/native"])
        #expect(requests.allSatisfy { $0.client == "ios" })
        #expect(body(requests.first) == ["client_id": "com.floowstate.phone"] as NSDictionary)
        #expect(body(requests.last) == [
            "client_id": "com.floowstate.phone", "identity_token": "identity.token",
            "authorization_code": "auth-code", "nonce": FixtureAPI.appleNonce,
        ] as NSDictionary)
    }

    @Test func signingOutForgetsTheToken() async {
        let session = Session.fixture(.member, token: "tok")
        let model = AccountModel()
        await model.signOut(session)
        #expect(session.tokens.read() == nil)
        #expect(!session.signedIn)
        #expect(FixtureAPI.requests.map(\.path) == ["/api/auth/sign-out"])
    }

    @Test func signingOutWithoutAConnectionStillSignsOut() async {
        let session = Session.fixture(.member, token: "tok")
        FixtureAPI.offline("/api/auth/sign-out")
        await AccountModel().signOut(session)
        #expect(session.tokens.read() == nil)
        #expect(!session.signedIn)
        #expect(FixtureAPI.requests.map(\.path) == ["/api/auth/sign-out"])
        #expect(FixtureAPI.requests.first?.authorization == "Bearer tok")
    }

    /// What a call through `api` throws, or nil.
    private func failure(_ call: @escaping @MainActor () async throws -> Void) -> Task<(any Error)?, Never> {
        Task { @MainActor in
            do {
                try await call()
                return nil
            } catch {
                return error
            }
        }
    }

    @Test func aRevokedSessionSignsTheAppOut() async throws {
        let session = Session.fixture(.member, token: "old")
        FixtureAPI.revoke("/api/account/devices")
        let error = try #require(await failure { _ = try await session.api.devices() }.value)
        _ = session.line(for: error, Lines.account, otherwise: Lines.generic)
        #expect(session.tokens.read() == nil)
        #expect(!session.signedIn)
    }

    @Test func aLateRevokedSessionAfterANewSignInLeavesTheMemberSignedIn() async throws {
        let session = Session.fixture(.member, token: "old")
        FixtureAPI.revoke("/api/account/devices")
        FixtureAPI.hold("/api/account/devices")
        let old = failure { _ = try await session.api.devices() }
        for _ in 0..<500 where !FixtureAPI.requests.contains(where: { $0.path == "/api/account/devices" }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        // The member signs in again while the old call is still out
        try session.tokens.write("new")
        session.didSignIn()
        FixtureAPI.release("/api/account/devices")
        let error = try #require(await old.value)
        _ = session.line(for: error, Lines.account, otherwise: Lines.generic)
        #expect(session.tokens.read() == "new")
        #expect(session.signedIn)
    }

    @Test func appleNonceIsFetchedAgainOnlyOnceItHasExpired() async {
        let session = Session.fixture(.member)
        let model = SignInModel()
        await model.prepareApple(session)
        await model.prepareApple(session)
        #expect(FixtureAPI.requests.count == 1)
        #expect(model.appleNonce == FixtureAPI.appleNonce)

        FixtureAPI.nonceLife(ms: 0)
        let stale = SignInModel()
        await stale.prepareApple(session)
        await stale.prepareApple(session)
        #expect(FixtureAPI.requests.count == 3)
        #expect(FixtureAPI.requests.allSatisfy { $0.path == "/api/auth/apple/nonce" })
    }

    @Test func appleSignInRecoversFromAFailedNonceFetch() async {
        let session = Session.fixture(.member)
        FixtureAPI.offline("/api/auth/apple/nonce")
        let model = SignInModel()
        await model.prepareApple(session)
        #expect(model.appleNonce == nil)
        #expect(model.appleError == "Sign in with Apple did not start. Try again, or use your email.")
        #expect(model.appleRetry)

        FixtureAPI.online("/api/auth/apple/nonce")
        await model.prepareApple(session)
        #expect(model.appleNonce == FixtureAPI.appleNonce)
        #expect(model.appleError == nil)
        #expect(!model.appleRetry)
    }

    @Test func appleSignInRetriesANetworkFailureEveryFiveSeconds() async {
        let session = Session.fixture(.member)
        FixtureAPI.offline("/api/auth/apple/nonce")
        let model = SignInModel()
        await model.prepareApple(session)
        #expect(model.appleRetry)
        #expect(model.appleNextFetch == .seconds(5))
    }

    @Test func appleSignInRetriesAfterTheAPIWasBrieflyUnavailable() async {
        let session = Session.fixture(.member)
        FixtureAPI.appleOutage(true)
        let model = SignInModel()
        await model.prepareApple(session)
        #expect(model.appleRetry)
        #expect(model.appleNextFetch == .seconds(5))

        FixtureAPI.appleOutage(false)
        await model.prepareApple(session)
        #expect(model.appleNonce == FixtureAPI.appleNonce)
        #expect(model.appleError == nil)
        #expect(!model.appleRetry)
    }

    @Test func appleSignInAfterARateLimitOffersRetryButDoesNotPoll() async {
        let session = Session.fixture(.member)
        FixtureAPI.appleRateLimited(true)
        let model = SignInModel()
        await model.prepareApple(session)
        #expect(model.appleRetry)
        #expect(model.appleNextFetch == nil)

        // The member presses Try again once the limit has passed
        FixtureAPI.appleRateLimited(false)
        await model.prepareApple(session)
        #expect(model.appleNonce == FixtureAPI.appleNonce)
        #expect(model.appleError == nil)
        #expect(!model.appleRetry)
        #expect(model.appleNextFetch != nil)
    }

    @Test func appleSignInNotConfiguredStopsAndOffersNoRetry() async {
        let session = Session.fixture(.member)
        FixtureAPI.appleNotConfigured()
        let model = SignInModel()
        await model.prepareApple(session)
        #expect(model.appleError == "Sign in with Apple is not available yet. Use your email.")
        #expect(!model.appleRetry)
        #expect(model.appleNextFetch == nil)
    }

    @Test func appleSignInSendsTheNonceAppleWasGiven() async throws {
        let session = Session.fixture(.member)
        FixtureAPI.nonceLife(ms: 0)
        let model = SignInModel()
        await model.prepareApple(session)
        let request = ASAuthorizationAppleIDProvider().createRequest()
        model.configure(request)
        // A refresh while Apple's sheet is open brings another nonce
        await model.prepareApple(session)
        #expect(model.appleNonce != nil)
        #expect(model.appleNonce != request.nonce)

        await model.signInWithApple(session, AppleCredential(identityToken: "identity.token", authorizationCode: "auth-code"))
        let sent = try #require(FixtureAPI.requests.last { $0.path == "/api/auth/apple/native" })
        #expect(body(sent)?["nonce"] as? String == request.nonce)
    }

    @Test func closingApplesSheetKeepsTheNonceAndSaysNothing() async {
        let session = Session.fixture(.member)
        let model = SignInModel()
        await model.prepareApple(session)
        model.appleFailed(ASAuthorizationError(.canceled))
        #expect(model.appleError == nil)
        let request = ASAuthorizationAppleIDProvider().createRequest()
        model.configure(request)
        #expect(request.nonce == FixtureAPI.appleNonce)
    }

    // MARK: Sign-in codes

    /// Stands in for the 30 seconds before Send a new code: each wait lasts until `advance()`.
    @MainActor private final class TestClock {
        private(set) var waits: [Duration] = []
        private var pending: [CheckedContinuation<Void, Never>] = []

        func wait(_ duration: Duration) async {
            waits.append(duration)
            await withCheckedContinuation { pending.append($0) }
        }

        func advance() {
            let due = pending
            pending = []
            due.forEach { $0.resume() }
        }
    }

    @MainActor private final class Spoken {
        var lines: [String] = []
    }

    /// Lets the tasks the model started run until `done`.
    private func settle(_ done: () -> Bool) async {
        for _ in 0..<1000 where !done() { await Task.yield() }
    }

    private static let tooManyTries = "Too many wrong codes. Send a new code. If that one does not work either, try again in an hour."

    private func codeStep(_ session: Session, _ clock: TestClock) async -> SignInModel {
        let model = SignInModel(wait: { await clock.wait($0) })
        model.email = "member@example.com"
        await model.sendCode(session)
        return model
    }

    @Test func sendANewCodeWaitsThirtySecondsAfterEverySend() async {
        let session = Session.fixture(.member)
        let clock = TestClock()
        let model = await codeStep(session, clock)
        #expect(model.step == .code)
        #expect(!model.canResend)
        await settle { clock.waits.count == 1 }
        #expect(clock.waits == [.seconds(30)])
        #expect(!model.canResend)

        clock.advance()
        await settle { model.canResend }
        #expect(model.canResend)

        model.code = "12"
        await model.resend(session)
        #expect(model.sent == "We sent a new code to member@example.com.")
        #expect(model.code.isEmpty)
        #expect(model.codeError == nil)
        #expect(!model.canResend)
        await settle { clock.waits.count == 2 }
        #expect(clock.waits == [.seconds(30), .seconds(30)])

        clock.advance()
        await settle { model.canResend }
        #expect(model.canResend)
        #expect(FixtureAPI.requests.map(\.path) == ["/api/auth/code/request", "/api/auth/code/request"])
        #expect(body(FixtureAPI.requests.last) == ["email": "member@example.com"] as NSDictionary)
    }

    @Test func aNewCodeThatCannotBeSentSaysWhyInTheCodeLine() async {
        let session = Session.fixture(.member)
        let clock = TestClock()
        let model = await codeStep(session, clock)
        await settle { clock.waits.count == 1 }
        clock.advance()
        await settle { model.canResend }

        FixtureAPI.codeRequestsLimited(true)
        await model.resend(session)
        #expect(model.codeError == "Too many codes requested. Try again later.")
        #expect(model.emailError == nil)
        #expect(model.sent == "We sent a code to member@example.com.")
        #expect(model.step == .code)
        // Nothing was sent, so the link works again at once
        #expect(model.canResend)
        #expect(clock.waits.count == 1)
    }

    @Test func aSpentCodeIsReplacedByANewCodeThatWorks() async {
        let session = Session.fixture(.member)
        let clock = TestClock()
        let model = await codeStep(session, clock)
        FixtureAPI.codeLimit(.spent)
        model.code = "123456"
        await model.verify(session)
        #expect(model.codeError == Self.tooManyTries)
        #expect(!session.signedIn)

        await settle { clock.waits.count == 1 }
        clock.advance()
        await settle { model.canResend }
        #expect(model.canResend)
        await model.resend(session)
        #expect(model.codeError == nil)
        #expect(model.sent == "We sent a new code to member@example.com.")

        model.code = "654321"
        await model.verify(session)
        #expect(model.codeError == nil)
        #expect(session.signedIn)
        clock.advance()
    }

    @Test func theHourlyLimitRefusesTheNewCodeTooAndKeepsSendANewCode() async {
        let session = Session.fixture(.member)
        let clock = TestClock()
        let model = await codeStep(session, clock)
        FixtureAPI.codeLimit(.locked)
        model.code = "123456"
        await model.verify(session)
        #expect(model.codeError == Self.tooManyTries)

        await settle { clock.waits.count == 1 }
        clock.advance()
        await settle { model.canResend }
        await model.resend(session)
        #expect(model.codeError == nil)
        #expect(model.sent == "We sent a new code to member@example.com.")

        model.code = "654321"
        await model.verify(session)
        #expect(model.codeError == Self.tooManyTries)
        #expect(!session.signedIn)
        await settle { clock.waits.count == 2 }
        clock.advance()
        await settle { model.canResend }
        #expect(model.canResend)
        #expect(FixtureAPI.requests.map(\.path) == [
            "/api/auth/code/request", "/api/auth/code/verify", "/api/auth/code/request", "/api/auth/code/verify",
        ])
    }

    @Test func signInErrorsUseTheWebsitesWords() async {
        let session = Session.fixture(.member)
        let model = SignInModel()
        model.email = "member.example.com"
        await model.sendCode(session)
        #expect(model.emailError == "Enter an email address like name@example.com.")
        #expect(FixtureAPI.requests.isEmpty)

        FixtureAPI.codeRequestsLimited(true)
        model.email = "member@example.com"
        await model.sendCode(session)
        #expect(model.emailError == "Too many codes requested. Try again later.")
        #expect(model.step == .start)

        FixtureAPI.codeRequestsLimited(false)
        await model.sendCode(session)
        #expect(model.emailError == nil)
        model.code = "000000"
        await model.verify(session)
        #expect(model.codeError == "That code is not right or has expired. Check the latest email, or send a new code.")

        FixtureAPI.codeLimit(.locked)
        await model.verify(session)
        #expect(model.codeError == Self.tooManyTries)
    }

    @Test func signInErrorsAndConfirmationsAreAnnouncedOnceEach() async {
        let spoken = Spoken()
        let real = announcer
        announcer = { spoken.lines.append($0) }
        defer { announcer = real }

        let session = Session.fixture(.member)
        let clock = TestClock()
        let model = SignInModel(wait: { await clock.wait($0) })
        model.email = "nope"
        await model.sendCode(session)
        model.email = "member@example.com"
        await model.sendCode(session)
        model.code = "000000"
        await model.verify(session)

        await settle { clock.waits.count == 1 }
        clock.advance()
        await settle { model.canResend }
        FixtureAPI.codeRequestsLimited(true)
        await model.resend(session)
        FixtureAPI.codeRequestsLimited(false)
        await model.resend(session)

        FixtureAPI.offline("/api/auth/apple/nonce")
        await model.prepareApple(session)
        // Still failing: the line stays and is not read again
        await model.prepareApple(session)
        model.appleFailed(AppleCredentialMissing())

        #expect(spoken.lines == [
            "Enter an email address like name@example.com.",
            "We sent a code to member@example.com.",
            "That code is not right or has expired. Check the latest email, or send a new code.",
            "Too many codes requested. Try again later.",
            "We sent a new code to member@example.com.",
            "Sign in with Apple did not start. Try again, or use your email.",
            "Sign in with Apple did not work. Try again, or use your email.",
        ])
        clock.advance()
    }

    // MARK: Messages

    @Test func messageAboutAClassNamesTheClass() async {
        let session = Session.fixture(.member, token: "tok")
        let model = MessageModel()
        model.text = "  How deep should the hold go?  "
        await model.send(session, classId: "c-bi-1", MessageModel.classLines)
        #expect(model.errorLine == nil)
        #expect(model.sent)
        #expect(model.text.isEmpty)
        let request = FixtureAPI.requests.last
        #expect(request?.path == "/api/messages" && request?.authorization == "Bearer tok")
        #expect(body(request) == ["kind": "class", "class_id": "c-bi-1", "body": "How deep should the hold go?"] as NSDictionary)
    }

    @Test func noteToUsIsAGeneralMessage() async {
        let session = Session.fixture(.member, token: "tok")
        let model = MessageModel()
        model.text = "Hello"
        await model.send(session, classId: nil, MessageModel.noteLines)
        #expect(model.sent)
        #expect(body(FixtureAPI.requests.last) == ["kind": "general", "body": "Hello"] as NSDictionary)
    }

    @Test func emptyMessageIsNotSent() async {
        let session = Session.fixture(.member, token: "tok")
        let model = MessageModel()
        model.text = "   "
        await model.send(session, classId: "c-bi-1", MessageModel.classLines)
        #expect(model.errorLine == "Write a message of up to 5,000 characters.")
        #expect(!model.sent)
        #expect(FixtureAPI.requests.isEmpty)
    }

    @Test func messageAboutAClassThatHasGoneSaysSo() async {
        let session = Session.fixture(.member, token: "tok")
        let model = MessageModel()
        model.text = "Hello"
        await model.send(session, classId: "c-gone", MessageModel.classLines)
        #expect(model.errorLine == "This class is no longer in the library.")
        #expect(!model.sent)
    }

    @Test func demoAccountCannotSendNotes() async {
        let session = Session.fixture(.demo, token: "tok")
        let model = MessageModel()
        model.text = "Hello"
        await model.send(session, classId: nil, MessageModel.noteLines)
        #expect(model.errorLine == "This is the demo account, so it cannot send notes.")
        #expect(!model.sent)
    }

    // MARK: Classes

    @Test func classTypeFilterListsTheFourTypes() {
        #expect(FilterGroup.allCases.map(\.name) == ["Length", "Body area", "Equipment", "Class type"])
        #expect(FilterGroup.type.options(in: FixtureAPI.classList) == ["Body Intelligence", "Strength", "Breathwork", "Sound"])
    }

    @Test func filtersWidenWithinAFilterAndNarrowAcrossFilters() {
        let classes = FixtureAPI.classList
        var filters = Filters()
        filters.toggle(.type, "Strength")
        filters.toggle(.type, "Breathwork")
        #expect(classes.filter(filters.matches).map(\.id) == ["c-strength-1", "c-strength-2", "c-breath-1"])
        filters.toggle(.kit, "No equipment")
        #expect(classes.filter(filters.matches).map(\.id) == ["c-breath-1"])
        #expect(filters.tags(in: classes).map(\.value) == ["No equipment", "Strength", "Breathwork"])
        #expect(FilterGroup.length.options(in: classes) == ["Under 20 min", "20 to 30 min", "Over 30 min"])
    }

    // MARK: Account

    @Test func membershipStatusLeavesOutMoney() async {
        let session = Session.fixture(.member, token: "tok")
        let model = AccountModel()
        await model.load(session)
        #expect(model.loadError == nil)
        #expect(model.planLines == ["Your membership is active."])
    }

    @Test func membershipLinesSayNothingAboutMoney() throws {
        func sub(_ status: String, trialEndsAt: Int? = nil, graceUntil: Int? = nil) throws -> Subscription {
            let json = #"{"status":"\#(status)","plan":"monthly","currency":"AUD","amount":3800,"paid_through":null,"trial_ends_at":\#(trialEndsAt.map { String($0) } ?? "null"),"grace_until":\#(graceUntil.map { String($0) } ?? "null"),"pause_starts_at":null,"pause_resumes_at":null,"pending_plan":null,"pending_plan_from":null,"lines":[]}"#
            return try JSONDecoder().decode(Subscription.self, from: Data(json.utf8))
        }
        let january = 1_799_928_000_000
        let trial = try sub("trialing", trialEndsAt: january)
        let pastDue = try sub("past_due")
        let unpaid = try sub("unpaid", graceUntil: january)
        #expect(Format.membership(trial, now: 0) == ["Your membership is active."])
        #expect(Format.membership(pastDue, now: 0) == ["There's a problem with your membership. Check your email."])
        #expect(Format.membership(unpaid, now: 0)
                == ["There's a problem with your membership. Check your email.", "You can keep watching until 14 January."])
    }

    @Test func aCancelledMembershipShowsWhenAccessEnds() throws {
        func cancelled(paidThrough: Int? = nil, trialEndsAt: Int? = nil, graceUntil: Int? = nil) throws -> Subscription {
            func value(_ ms: Int?) -> String { ms.map { String($0) } ?? "null" }
            let json = #"{"status":"cancelled","plan":"monthly","currency":"AUD","amount":3800,"paid_through":\#(value(paidThrough)),"trial_ends_at":\#(value(trialEndsAt)),"grace_until":\#(value(graceUntil)),"pause_starts_at":null,"pause_resumes_at":null,"pending_plan":null,"pending_plan_from":null,"lines":[]}"#
            return try JSONDecoder().decode(Subscription.self, from: Data(json.utf8))
        }
        let december = 1_797_000_000_000
        let january = 1_799_928_000_000
        let kept = "Your class history is kept if you come back."
        // A trial cancelled before any payment: access lasts to the end of the trial
        #expect(Format.membership(try cancelled(trialEndsAt: january), now: december)
                == ["You can keep watching until 14 January.", kept])
        // A renewal that failed, then a cancel: access lasts to the end of the grace period
        #expect(Format.membership(try cancelled(paidThrough: december, graceUntil: january), now: december)
                == ["You can keep watching until 14 January.", kept])
        #expect(Format.membership(try cancelled(paidThrough: december), now: january) == [kept])
    }

    @Test func theAccountSaysWhatItsEmailAddressIs() throws {
        func me(_ email: String?, verified: Bool) throws -> Me {
            let address = email.map { "\"\($0)\"" } ?? "null"
            let json = #"{"id":"m-1","email":\#(address),"email_verified":\#(verified),"apple_linked":true,"status":"active","is_demo":false,"access":true,"subscription":null}"#
            return try JSONDecoder().decode(Me.self, from: Data(json.utf8))
        }
        #expect(Format.email(try me("member@example.com", verified: true)) == "member@example.com")
        #expect(Format.email(try me("member@example.com", verified: false)) == "member@example.com, not confirmed")
        #expect(Format.email(try me(nil, verified: false)) == "No email address on this account")
        // Nothing in the app adds or confirms an address, so no line sends the member to do so
        #expect(Lines.account["email_unverified"] == "This needs a confirmed email address on your account.")
        #expect(MessageModel.classLines.own["email_unverified"] == "Messages need a confirmed email address on your account, so we can reply.")
    }

    @Test func accountShowsWhenTheDevicesListFails() async {
        let session = Session.fixture(.member, token: "tok")
        FixtureAPI.offline("/api/account/devices")
        let model = AccountModel()
        await model.load(session)
        #expect(model.loadError == nil)
        #expect(model.me?.email == "member@example.com")
        #expect(model.devicesError == "Your devices could not load. Check your connection and try again.")
    }

    @Test func signingOutADeviceDropsItFromTheList() async throws {
        let session = Session.fixture(.member, token: "tok")
        let model = AccountModel()
        await model.load(session)
        #expect(model.devices.map(\.id) == ["s-phone", "s-web", "s-tv"])
        let web = try #require(model.devices.first { $0.id == "s-web" })
        await model.signOut(device: web, session)
        #expect(model.devicesError == nil)
        #expect(model.devices.map(\.id) == ["s-phone", "s-tv"])
        #expect(FixtureAPI.requests.contains {
            $0.method == "DELETE" && $0.path == "/api/account/devices/s-web" && $0.authorization == "Bearer tok"
        })
    }

    @Test func signingOutADeviceAsksToConfirmThenTriesAgain() async throws {
        let session = Session.fixture(.member, token: "tok")
        FixtureAPI.askForStepUp()
        let model = AccountModel()
        await model.load(session)
        let web = try #require(model.devices.first { $0.id == "s-web" })
        let signOut = Task { await model.signOut(device: web, session) }
        for _ in 0..<500 where !session.stepUp.shown {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(session.stepUp.shown)
        #expect(session.stepUp.sent == "We sent a code to member@example.com. Enter it to carry on.")
        #expect(session.stepUp.showCode && !session.stepUp.showApple)
        session.stepUp.code = "123 456"
        await session.stepUp.confirm(session)
        await signOut.value
        #expect(!session.stepUp.shown)
        #expect(model.devicesError == nil)
        #expect(model.devices.map(\.id) == ["s-phone", "s-tv"])
        let calls = FixtureAPI.requests.dropFirst(2).map { "\($0.method) \($0.path)" }
        #expect(calls == ["DELETE /api/account/devices/s-web", "POST /api/auth/step-up/request", "POST /api/auth/step-up/verify",
                          "DELETE /api/account/devices/s-web", "GET /api/account/devices"])
        #expect(body(FixtureAPI.requests.first { $0.path == "/api/auth/step-up/verify" }) == ["code": "123456"] as NSDictionary)
    }

    @Test func deletingSignsOutAndSaysSo() async throws {
        let session = Session.fixture(.member, token: "tok")
        let account = AccountModel()
        await account.load(session)
        let me = try #require(account.me)
        await DeleteAccountModel().delete(session, me: me)
        #expect(session.deleted)
        #expect(!session.signedIn)
        #expect(session.tokens.read() == nil)
        #expect(body(FixtureAPI.requests.last) == ["confirm": true] as NSDictionary)
    }

    @Test func deletingWithoutAConfirmedAddressPromisesNoEmail() async throws {
        let session = Session.fixture(.member, token: "tok")
        let json = #"{"id":"m-apple","email":null,"email_verified":false,"apple_linked":true,"status":"active","is_demo":false,"access":true,"subscription":null}"#
        let me = try JSONDecoder().decode(Me.self, from: Data(json.utf8))
        await DeleteAccountModel().delete(session, me: me)
        #expect(session.deleted)
        #expect(session.deletedLine == "You are signed out.")

        let account = AccountModel()
        let member = Session.fixture(.member, token: "tok")
        await account.load(member)
        await DeleteAccountModel().delete(member, me: try #require(account.me))
        #expect(member.deletedLine == "You are signed out. We will email you when it is done.")
    }

    @Test func deletingShowsThePaidTimeFirst() async {
        let session = Session.fixture(.member, token: "tok")
        let model = DeleteAccountModel()
        await model.preview(session)
        #expect(model.previewLines == ["Your membership is paid until 14 January.",
                                       "If you cancel instead, you keep watching until 14 January and your class history is kept."])
        #expect(model.canDelete)
        #expect(FixtureAPI.requests.map(\.path) == ["/api/account/delete"])
        #expect(body(FixtureAPI.requests.first) == [:] as NSDictionary)
        #expect(!session.deleted)
    }

    @Test func theDemoAccountsRefusedPreviewIsNoWarning() async {
        let session = Session.fixture(.demo, token: "tok")
        let model = DeleteAccountModel()
        await model.preview(session)
        #expect(model.previewLines.isEmpty)
        #expect(model.canDelete)
    }

    @Test func deletingWaitsUntilThePaidTimeHasLoaded() async throws {
        let session = Session.fixture(.member, token: "tok")
        let account = AccountModel()
        await account.load(session)
        let me = try #require(account.me)
        FixtureAPI.offline("/api/account/delete")
        let model = DeleteAccountModel()
        #expect(!model.canDelete)
        await model.preview(session)
        #expect(model.previewLines == ["We could not check whether you have paid time left."])
        #expect(model.previewFailed)
        #expect(!model.canDelete)

        FixtureAPI.online("/api/account/delete")
        await model.preview(session)
        #expect(model.previewLines == ["Your membership is paid until 14 January.",
                                       "If you cancel instead, you keep watching until 14 January and your class history is kept."])
        #expect(!model.previewFailed)
        #expect(model.canDelete)
        await model.delete(session, me: me)
        #expect(session.deleted)
    }

    @Test func demoAccountGetsAPlainLine() async throws {
        let session = Session.fixture(.demo, token: "tok")
        let account = AccountModel()
        await account.load(session)
        let me = try #require(account.me)
        let model = DeleteAccountModel()
        await model.delete(session, me: me)
        #expect(model.errorLine == "This is the demo account, so it cannot be changed.")
        #expect(session.signedIn)
    }

    @Test func lapsedMemberSeesTheirMembershipHasEnded() async {
        let session = Session.fixture(.lapsed, token: "tok")
        let model = AccountModel()
        await model.load(session)
        #expect(model.planLines == ["Your membership has ended.", "Your class history is kept if you come back."])
    }

    // MARK: Errors and confirmations for VoiceOver

    /// Words a reader app does not show, as the UI tests check on every screen.
    private static let banned = ["buy", "price", "$", "subscribe", "join", "sign up", "trial", "free", "charged", "http", "www."]

    private func expectReaderSafe(_ lines: [String]) {
        for line in lines {
            for word in Self.banned where line.lowercased().contains(word) {
                Issue.record("\"\(line)\" has \"\(word)\"")
            }
        }
    }

    /// Swaps VoiceOver's announcer for a list of what it was asked to say; `stop` puts the real one back.
    private func listen() -> (Spoken, stop: @MainActor () -> Void) {
        let spoken = Spoken()
        let real = announcer
        announcer = { spoken.lines.append($0) }
        return (spoken, { announcer = real })
    }

    @Test func pageLoadErrorsUseTheWebsitesWordsAndAreAnnouncedWhenTheyAppear() async {
        let (spoken, stop) = listen()
        defer { stop() }
        let session = Session.fixture(.member, token: "tok")
        for path in ["/api/me", "/api/classes", "/api/practice", "/api/account/devices"] { FixtureAPI.offline(path) }

        // Each loads twice: the line is still up after the second failure, so it is not read again
        let today = TodayModel()
        await today.load(session)
        await today.load(session)
        #expect(today.state == .failed("Today could not load. Check your connection and try again."))
        let classes = ClassesModel()
        await classes.load(session)
        await classes.load(session)
        #expect(classes.failed == "Classes could not load. Check your connection and try again.")
        let practice = PracticeModel()
        await practice.load(session)
        await practice.load(session)
        #expect(practice.failed == "Your practice could not load. Check your connection and try again.")
        let account = AccountModel()
        await account.load(session)
        await account.load(session)
        #expect(account.loadError == "Your account could not load. Check your connection and try again.")
        #expect(account.devicesError == "Your devices could not load. Check your connection and try again.")
        let page = ClassPageModel(id: "c-bi-1")
        await page.load(session, player: nil)
        await page.load(session, player: nil)
        #expect(page.loadError == "This class could not load. Check your connection and try again.")

        #expect(spoken.lines == [
            "Today could not load. Check your connection and try again.",
            "Classes could not load. Check your connection and try again.",
            "Your practice could not load. Check your connection and try again.",
            "Your account could not load. Check your connection and try again.",
            "Your devices could not load. Check your connection and try again.",
            "This class could not load. Check your connection and try again.",
        ])
        expectReaderSafe(spoken.lines)
    }

    @Test func savingAndRemovingAClassAreAnnounced() async {
        let (spoken, stop) = listen()
        defer { stop() }
        let session = Session.fixture(.member, token: "tok")
        let page = ClassPageModel(id: "c-bi-1")
        await page.load(session, player: nil)
        #expect(!page.saved)
        await page.toggleSave(session)
        #expect(page.saved)
        await page.toggleSave(session)
        #expect(!page.saved)
        FixtureAPI.offline("/api/saved/c-bi-1")
        await page.toggleSave(session)
        #expect(page.saveError == "This class could not be saved. Try again.")
        #expect(spoken.lines == ["This class is saved.", "This class is no longer saved.", "This class could not be saved. Try again."])
        expectReaderSafe(spoken.lines)
    }

    @Test func messagesSayWhetherTheyWereSent() async {
        let (spoken, stop) = listen()
        defer { stop() }
        let session = Session.fixture(.member, token: "tok")
        let message = MessageModel()
        message.text = "   "
        await message.send(session, classId: "c-bi-1", MessageModel.classLines)
        message.text = "How deep should the hold go?"
        await message.send(session, classId: "c-bi-1", MessageModel.classLines)
        let note = MessageModel()
        note.text = "Hello"
        await note.send(session, classId: nil, MessageModel.noteLines)
        #expect(spoken.lines == [
            "Write a message of up to 5,000 characters.",
            "Thanks for writing. A person will reply within one working day.",
            "Thank you, we have your note.",
        ])
        expectReaderSafe(spoken.lines)
    }

    @Test func signingOutADeviceSaysSo() async throws {
        let (spoken, stop) = listen()
        defer { stop() }
        let session = Session.fixture(.member, token: "tok")
        let model = AccountModel()
        await model.load(session)
        let web = try #require(model.devices.first { $0.id == "s-web" })
        let tv = try #require(model.devices.first { $0.id == "s-tv" })
        await model.signOut(device: web, session)
        FixtureAPI.offline("/api/account/devices/s-tv")
        await model.signOut(device: tv, session)
        // A failed sign-out is a plain line: Try again in the box would only reload the list
        #expect(model.signOutError == Lines.generic)
        #expect(model.devicesError == nil)
        #expect(spoken.lines == ["Web browser is signed out.", "Something went wrong. Please try again."])

        // The list itself failing to come back is a load failure, in the box
        FixtureAPI.offline("/api/account/devices")
        await model.signOut(device: tv, session)
        #expect(model.devicesError == "Your devices could not load. Check your connection and try again.")
        expectReaderSafe(spoken.lines)
    }

    @Test func deleteAccountErrorsAreAnnounced() async throws {
        let (spoken, stop) = listen()
        defer { stop() }
        let session = Session.fixture(.member, token: "tok")
        FixtureAPI.offline("/api/account/delete")
        await DeleteAccountModel().preview(session)
        let demo = Session.fixture(.demo, token: "tok")
        let account = AccountModel()
        await account.load(demo)
        await DeleteAccountModel().delete(demo, me: try #require(account.me))
        #expect(spoken.lines == ["We could not check whether you have paid time left.",
                                 "This is the demo account, so it cannot be changed."])
        expectReaderSafe(spoken.lines)
    }

    private static let stepUpWrongCode =
        "That code is not right or has expired. Check the latest email, or choose Not now and start again for a new code."

    private static let stepUpTooManyTries =
        "Too many wrong codes. Choose Not now and start again for a new code. If that one does not work either, try again in an hour."

    /// Starts a device sign-out that wants a step-up, and waits for the sheet.
    private func stepUpShown(_ session: Session, me: Me) async throws -> Task<Void, Never> {
        FixtureAPI.askForStepUp()
        let signOut = Task { @MainActor in
            _ = try? await session.stepUp.guarded(session, me: me) { try await session.api.signOutDevice(sessionId: "s-web") }
        }
        for _ in 0..<500 where !session.stepUp.shown {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(session.stepUp.shown)
        return signOut
    }

    @Test func stepUpSaysWhatWasSentAndEachError() async throws {
        let (spoken, stop) = listen()
        defer { stop() }
        let session = Session.fixture(.member, token: "tok")
        let account = AccountModel()
        await account.load(session)
        let signOut = try await stepUpShown(session, me: try #require(account.me))

        session.stepUp.code = "000000"
        await session.stepUp.confirm(session)
        #expect(session.stepUp.errorLine == Self.stepUpWrongCode)
        FixtureAPI.codeLimit(.locked)
        await session.stepUp.confirm(session)
        // The sheet has no Send a new code: a new code comes from starting again
        #expect(session.stepUp.errorLine == Self.stepUpTooManyTries)
        // Each failed try moves VoiceOver to the error
        #expect(session.stepUp.failures == 2)
        session.stepUp.finish(false)
        await signOut.value

        #expect(spoken.lines == [
            "We sent a code to member@example.com. Enter it to carry on.",
            Self.stepUpWrongCode,
            Self.stepUpTooManyTries,
        ])
        expectReaderSafe(spoken.lines)
    }

    @Test func stepUpWithAppleSaysWhenAppleDidNotStart() async throws {
        let (spoken, stop) = listen()
        defer { stop() }
        let session = Session.fixture(.member, token: "tok")
        let json = #"{"id":"m-member","email":"member@example.com","email_verified":true,"apple_linked":true,"status":"active","is_demo":false,"access":true,"subscription":null}"#
        let me = try JSONDecoder().decode(Me.self, from: Data(json.utf8))
        let signOut = try await stepUpShown(session, me: me)
        FixtureAPI.offline("/api/auth/apple/nonce")
        await session.stepUp.confirmWithApple(session)
        #expect(session.stepUp.errorLine == Lines.generic)
        #expect(session.stepUp.failures == 1)
        session.stepUp.finish(false)
        await signOut.value
        #expect(spoken.lines == ["We sent a code to member@example.com. Enter it, or confirm with Apple, to carry on.", Lines.generic])
    }

    @Test func tryAgainReadsTheErrorAgainWhenItFailsAgain() async {
        let (spoken, stop) = listen()
        defer { stop() }
        let session = Session.fixture(.member, token: "tok")
        FixtureAPI.offline("/api/me")
        let today = TodayModel()
        await today.load(session)
        await today.retry(session)
        let account = AccountModel()
        await account.load(session)
        await account.retry(session)
        let line = "Today could not load. Check your connection and try again."
        let accountLine = "Your account could not load. Check your connection and try again."
        #expect(spoken.lines == [line, line, accountLine, accountLine])

        FixtureAPI.online("/api/me")
        await today.retry(session)
        #expect(today.state == .ready(FixtureAPI.classList[0]))
    }

    /// Waits until the stand-in API has been asked for `path`.
    private func asked(_ path: String) async throws {
        for _ in 0..<500 where !FixtureAPI.requests.contains(where: { $0.path == path }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(FixtureAPI.requests.contains { $0.path == path })
    }

    /// Leaving a page cancels its load: that is no failure, so nothing is shown or said.
    @Test func aCancelledLoadShowsAndSaysNothing() async throws {
        let (spoken, stop) = listen()
        defer { stop() }
        let session = Session.fixture(.member, token: "tok")

        let today = TodayModel()
        FixtureAPI.hold("/api/me")
        FixtureAPI.offline("/api/me")
        let todayLoad = Task { await today.load(session) }
        try await asked("/api/me")
        todayLoad.cancel()
        FixtureAPI.release("/api/me")
        await todayLoad.value
        #expect(today.state == .loading)

        let classes = ClassesModel()
        FixtureAPI.hold("/api/classes")
        FixtureAPI.offline("/api/classes")
        let classesLoad = Task { await classes.load(session) }
        try await asked("/api/classes")
        classesLoad.cancel()
        FixtureAPI.release("/api/classes")
        await classesLoad.value
        #expect(classes.failed == nil)

        let delete = DeleteAccountModel()
        FixtureAPI.hold("/api/account/delete")
        FixtureAPI.offline("/api/account/delete")
        let preview = Task { await delete.preview(session) }
        try await asked("/api/account/delete")
        preview.cancel()
        FixtureAPI.release("/api/account/delete")
        await preview.value
        #expect(!delete.previewFailed)
        #expect(delete.previewLines.isEmpty)

        #expect(spoken.lines.isEmpty)
    }

    /// "Deleting also stops your payments." only where there are payments to stop.
    @Test func deletingSaysPaymentsStopOnlyWhenThereArePayments() async throws {
        func me(_ status: String?) throws -> Me {
            let sub = status.map { #"{"status":"\#($0)","plan":"monthly","currency":"AUD","amount":3800,"paid_through":null,"trial_ends_at":1799928000000,"grace_until":null,"pause_starts_at":null,"pause_resumes_at":null,"pending_plan":null,"pending_plan_from":null,"lines":[]}"# } ?? "null"
            let json = #"{"id":"m-1","email":"member@example.com","email_verified":true,"apple_linked":false,"status":"active","is_demo":false,"access":true,"subscription":\#(sub)}"#
            return try JSONDecoder().decode(Me.self, from: Data(json.utf8))
        }
        // Paid time left: the member pays
        let paying = DeleteAccountModel()
        await paying.preview(Session.fixture(.member, token: "tok"))
        #expect(paying.stopsPayments(try me("active")))

        // No paid time: complimentary, ended, or no membership
        let demo = DeleteAccountModel()
        await demo.preview(Session.fixture(.demo, token: "tok"))
        #expect(!demo.stopsPayments(try me("comp")))
        let ended = DeleteAccountModel()
        await ended.preview(Session.fixture(.lapsed, token: "tok"))
        #expect(!ended.stopsPayments(try me("ended")))
        #expect(!ended.stopsPayments(try me(nil)))
        // A trial is paid for once it ends
        #expect(ended.stopsPayments(try me("trialing")))
    }

    /// A paused membership charges again when it resumes, so deleting stops its payments too.
    @Test func deletingAPausedMembershipSaysPaymentsStop() async throws {
        let json = #"{"id":"m-1","email":"member@example.com","email_verified":true,"apple_linked":false,"status":"active","is_demo":false,"access":false,"subscription":{"status":"paused","plan":"monthly","currency":"AUD","amount":3800,"paid_through":null,"trial_ends_at":null,"grace_until":null,"pause_starts_at":null,"pause_resumes_at":1799928000000,"pending_plan":null,"pending_plan_from":null,"lines":[]}}"#
        let paused = try JSONDecoder().decode(Me.self, from: Data(json.utf8))
        // No paid time left to show
        let model = DeleteAccountModel()
        await model.preview(Session.fixture(.lapsed, token: "tok"))
        #expect(model.previewLines.isEmpty)
        #expect(model.stopsPayments(paused))
    }

    // MARK: Screens

    @Test func tabsHaveOutlineSymbolsFilledWhenChosen() {
        #expect([Place.today, .classes, .practice, .account].map(\.name) == ["Today", "Classes", "Your practice", "Account"])
        #expect([Place.today, .classes, .practice, .account].map { $0.symbol(selected: false) }
                == ["sun.horizon", "square.grid.2x2", "bookmark", "person.crop.circle"])
        #expect(Place.classes.symbol(selected: true) == "square.grid.2x2.fill")
    }

    @Test func theFilterButtonCountsTheClassesItWillShow() {
        var filters = Filters()
        let classes = FixtureAPI.classList
        #expect(Format.showClasses(classes.filter(filters.matches).count) == "Show 6 classes")
        filters.toggle(.type, "Breathwork")
        #expect(Format.showClasses(classes.filter(filters.matches).count) == "Show 1 class")
        filters.toggle(.area, "Spine")
        #expect(Format.showClasses(classes.filter(filters.matches).count) == "Show 0 classes")
    }

    @Test func aNonMemberSeesWhichAccountIsSignedIn() async throws {
        func me(_ email: String?) throws -> Me {
            let address = email.map { "\"\($0)\"" } ?? "null"
            let json = #"{"id":"m-1","email":\#(address),"email_verified":true,"apple_linked":true,"status":"active","is_demo":false,"access":false,"subscription":null}"#
            return try JSONDecoder().decode(Me.self, from: Data(json.utf8))
        }
        #expect(Format.signedInAs(try me("visitor@example.com")) == "You are signed in as visitor@example.com.")
        #expect(Format.signedInAs(try me(nil)) == "You are signed in with Apple.")
        expectReaderSafe([Format.signedInAs(try me(nil)), "Use a different email", "Deleting also stops your payments.",
                          ClassPageModel.demoSave, Format.showClasses(3)])

        let session = Session.fixture(.visitor, token: "tok")
        let today = TodayModel()
        await today.load(session)
        guard case .notMember(let shown) = today.state else {
            Issue.record("Today shows \(today.state), not the non-member page")
            return
        }
        #expect(Format.signedInAs(shown) == "You are signed in as visitor@example.com.")
    }

    // MARK: Pictures and Continue

    @Test func eachPageGetsTheClassPictureFromTheAPI() async throws {
        let session = Session.fixture(.member, token: "tok")
        let today = TodayModel()
        await today.load(session)
        guard case .ready(let item) = today.state else {
            Issue.record("Today shows \(today.state), not a class")
            return
        }
        #expect(item.thumbURL == FixtureAPI.thumb("c-bi-1"))

        let classes = ClassesModel()
        await classes.load(session)
        #expect(classes.classes.count == 6)
        for item in classes.classes {
            #expect(item.thumbURL != nil, "\(item.id)")
            #expect(item.thumbURL == FixtureAPI.thumb(item.id), "\(item.id)")
        }

        let practice = PracticeModel()
        await practice.load(session)
        for row in practice.saved + practice.history {
            #expect(row.item.thumbURL == FixtureAPI.thumb(row.item.id), "\(row.item.id)")
        }

        // The class page loads its class directly, as ClassDetail
        let page = ClassPageModel(id: "c-strength-1")
        await page.load(session, player: nil)
        #expect(page.detail?.thumbURL == FixtureAPI.thumb("c-strength-1"))

        // The stand-in's stills are drawn on the phone: none comes from the network
        let still = try #require(FixtureAPI.thumb("c-strength-1"))
        #expect(still.isFileURL)
        #expect(FileManager.default.fileExists(atPath: still.path))
    }

    @Test func todaysButtonReadsContinueForAClassLeftPartWay() async {
        let session = Session.fixture(.member, token: "tok")
        let today = TodayModel()
        await today.load(session)
        #expect(today.state == .ready(FixtureAPI.classList[0]))
        #expect(today.continues)

        // No saved place to be had: the class still shows, with Play
        let again = TodayModel()
        FixtureAPI.offline("/api/progress/c-bi-1")
        await again.load(session)
        #expect(again.state == .ready(FixtureAPI.classList[0]))
        #expect(!again.continues)
    }

    @Test func practiceMarksClassesLeftPartWay() async throws {
        let session = Session.fixture(.member, token: "tok")
        // Morning flow was left part way; Hips and walking has no place saved
        _ = try await session.api.save(classId: "c-bi-1")
        let model = PracticeModel()
        await model.load(session)
        #expect(model.saved.map(\.item.id) == ["c-bi-1", "c-bi-2"])
        #expect(model.saved.map(\.before) == ["Continue", nil])
        // Newest first: Continue on Morning flow's newest play only, and none on Long strength, played to its end
        #expect(model.history.map(\.item.id) == ["c-bi-1", "c-strength-1", "c-bi-1"])
        #expect(model.history.map(\.before) == [Format.date(1_797_600_000_000) + " · Continue",
                                                Format.date(1_797_500_000_000),
                                                Format.date(1_797_400_000_000)])
    }

    /// An API from before pictures and the finished flag: the pages still load, with grey blocks, and the saved place
    /// alone decides Continue, so Long strength, played to its end, is marked too.
    @Test func anOlderAPIShowsNoPicturesAndMarksBySavedPlaceAlone() async throws {
        let session = Session.fixture(.member, token: "tok")
        FixtureAPI.oldShape()
        _ = try await session.api.save(classId: "c-bi-1")
        let model = PracticeModel()
        await model.load(session)
        #expect(model.failed == nil)
        #expect(model.saved.map(\.item.id) == ["c-bi-1", "c-bi-2"])
        #expect(model.saved.map(\.before) == ["Continue", nil])
        #expect(model.history.map(\.before) == [Format.date(1_797_600_000_000) + " · Continue",
                                                Format.date(1_797_500_000_000) + " · Continue",
                                                Format.date(1_797_400_000_000)])
        #expect((model.saved + model.history).allSatisfy { $0.item.thumbURL == nil })

        let page = ClassPageModel(id: "c-bi-1")
        await page.load(session, player: nil)
        #expect(page.loadError == nil)
        #expect(page.detail?.thumbURL == nil)
    }
}
