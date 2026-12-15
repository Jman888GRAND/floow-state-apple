import AuthenticationServices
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

    @Test func deleteShowsCancelInsteadWhenTheAPIOffersIt() async {
        let session = Session.fixture(.member, token: "tok")
        let model = DeleteAccountModel()
        await model.load(session)
        #expect(model.errorLine == nil)
        #expect(model.cancelInstead?.line == "Cancel instead and keep watching until 14 January")
        #expect(body(FixtureAPI.requests.last) == [:] as NSDictionary)
    }

    @Test func deleteShowsNoCancelInsteadWhenItIsNull() async {
        let session = Session.fixture(.lapsed, token: "tok")
        let model = DeleteAccountModel()
        await model.load(session)
        #expect(model.errorLine == nil)
        #expect(model.cancelInstead == nil)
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

    @Test func demoAccountGetsAPlainLine() async throws {
        let session = Session.fixture(.demo, token: "tok")
        let model = DeleteAccountModel()
        await model.load(session)
        #expect(model.errorLine == "This is the demo account, so it cannot be changed.")
        #expect(session.signedIn)
    }

    @Test func lapsedMemberSeesTheirMembershipHasEnded() async {
        let session = Session.fixture(.lapsed, token: "tok")
        let model = AccountModel()
        await model.load(session)
        #expect(model.planLines == ["Your membership has ended.", "Your class history is kept if you come back."])
    }
}
