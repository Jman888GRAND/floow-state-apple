import Foundation
import Testing
@testable import FloowKit

private typealias Check = @Sendable (_ node: JSONValue, _ at: String) -> Void

private func model<T: Codable & Sendable>(_ type: T.Type) -> Check {
    { node, at in checkModel(type, node, at) }
}

private struct RouteModels: Sendable {
    var request: Check?
    var query: Check?
    var responses: [String: Check]
}

private let shapeModels: [String: Check] = [
    "AppOpenProps": model(AppOpenProps.self),
    "CastStartProps": model(CastStartProps.self),
    "ClassDetail": model(ClassDetail.self),
    "ClassSummary": model(ClassSummary.self),
    "Device": model(Device.self),
    "EndScreenProps": model(EndScreenProps.self),
    "Me": model(Me.self),
    "PlaybackErrorProps": model(PlaybackErrorProps.self),
    "Subscription": model(Subscription.self),
]

private let routeModels: [String: RouteModels] = [
    "POST /api/account/apple/link": .init(request: model(CodeBody.self), responses: ["200": model(AppleLinked.self)]),
    "POST /api/account/apple/native": .init(request: model(AppleProofRequest.self), responses: ["200": model(AppleProof.self)]),
    "POST /api/account/delete": .init(request: model(DeleteAccountRequest.self), responses: [
        "200": { node, at in
            checkModel(DeleteAccountResponse.self, node, at)
            checkModel(CancelInstead.self, node["properties"]?["cancel_instead"] ?? .null, "\(at).cancel_instead")
        },
        "202": model(DeleteAccountAccepted.self),
    ]),
    "GET /api/account/devices": .init(responses: ["200": model(DevicesResponse.self)]),
    "DELETE /api/account/devices/:sessionId": .init(responses: ["200": model(SignedOut.self)]),
    "POST /api/account/email/confirm": .init(request: model(CodeBody.self), responses: ["200": model(EmailConfirmed.self)]),
    "POST /api/account/email/start": .init(request: model(EmailStartRequest.self), responses: ["200": model(Sent.self)]),
    "POST /api/auth/apple/native": .init(request: model(AppleSignInRequest.self), responses: ["200": model(AppleSignIn.self)]),
    "POST /api/auth/apple/nonce": .init(request: model(AppleNonceRequest.self), responses: ["200": model(AppleNonce.self)]),
    "POST /api/auth/code/request": .init(request: model(CodeRequest.self), responses: ["200": model(Sent.self)]),
    "POST /api/auth/code/verify": .init(request: model(CodeVerifyRequest.self), responses: ["200": model(CodeSignIn.self)]),
    "POST /api/auth/sign-out": .init(request: model(EmptyObject.self), responses: ["200": model(SignedOut.self)]),
    "POST /api/auth/sign-out-everywhere": .init(request: model(EmptyObject.self), responses: ["200": model(SignedOutEverywhere.self)]),
    "POST /api/auth/step-up/request": .init(request: model(EmptyObject.self), responses: ["200": model(Sent.self)]),
    "POST /api/auth/step-up/verify": .init(request: model(CodeBody.self), responses: ["200": model(StepUp.self)]),
    "POST /api/auth/tv/confirm-lookup": .init(request: model(UserCodeBody.self), responses: ["200": model(TVLookup.self)]),
    "POST /api/auth/tv/poll": .init(request: model(TVPollRequest.self), responses: ["200": model(TVPoll.self)]),
    "POST /api/auth/tv/start": .init(request: model(EmptyObject.self), responses: ["200": model(TVStart.self)]),
    "GET /api/classes": .init(query: model(ClassesQuery.self), responses: ["200": model(ClassesResponse.self)]),
    "GET /api/classes/:id": .init(responses: ["200": model(ClassDetail.self)]),
    "POST /api/events": .init(request: { node, at in checkEvent(node, at) }, responses: ["202": model(EmptyObject.self)]),
    "GET /api/me": .init(responses: ["200": model(Me.self)]),
    "POST /api/messages": .init(request: model(MessageRequest.self), responses: ["201": model(MessageCreated.self)]),
    "POST /api/play/:classId": .init(request: model(PlayRequest.self), responses: ["200": model(PlayGrant.self)]),
    "POST /api/plays/:playId/report": .init(request: model(PlayReport.self), responses: ["200": model(PlayReportAccepted.self)]),
    "GET /api/practice": .init(responses: ["200": { node, at in
        checkModel(Practice.self, node, at)
        checkModel(PracticeHistoryItem.self, node["properties"]?["history"]?["items"] ?? .null, "\(at).history[]")
        checkModel(ClassProgress.self, node["properties"]?["progress"]?["items"] ?? .null, "\(at).progress[]")
    }]),
    "GET /api/progress/:classId": .init(responses: ["200": model(Progress.self)]),
    "DELETE /api/saved/:classId": .init(responses: ["200": model(Saved.self)]),
    "PUT /api/saved/:classId": .init(responses: ["200": model(Saved.self)]),
    "GET /api/series": .init(responses: ["200": { node, at in
        checkModel(SeriesList.self, node, at)
        checkModel(Series.self, node["properties"]?["series"]?["items"] ?? .null, "\(at).series[]")
    }]),
    "GET /api/today": .init(responses: ["200": model(Today.self)]),
    "POST /api/tv/confirm": .init(request: model(UserCodeBody.self), responses: ["200": model(TVConfirmed.self)]),
]

struct EnumModel: Sendable {
    let cases: [String]          // the listed cases, without the catch-all
    let catchesUnknown: Bool     // a value outside the schema decodes as `unknown`
    let locations: [String]
}

private func enumModel<E: CaseIterable & RawRepresentable<String> & Codable & Equatable>(
    _ type: E.Type, _ locations: [String]
) -> EnumModel {
    let fallback = try? JSONDecoder().decode(E.self, from: Data(#""not_in_schema""#.utf8))
    return EnumModel(cases: E.allCases.filter { $0 != fallback }.map(\.rawValue),
                     catchesUnknown: fallback?.rawValue == "unknown", locations: locations)
}

// Each Swift enum and every place in the schema that uses it.
let enumModels: [EnumModel] = [
    enumModel(ClassType.self, ["ClassSummary.type", "ClassDetail.type", "GET /api/classes query.type"]),
    enumModel(ClientKind.self, ["AppOpenProps.client"]),
    enumModel(DeviceClient.self, ["Device.client"]),
    enumModel(CastTarget.self, ["CastStartProps.target", "POST /api/play/:classId request.casting"]),
    enumModel(EndScreenChoice.self, ["EndScreenProps.choice"]),
    enumModel(MemberStatus.self, ["Me.status"]),
    enumModel(SubscriptionStatus.self, ["Subscription.status"]),
    enumModel(Plan.self, ["Subscription.plan", "Subscription.pending_plan"]),
    enumModel(Currency.self, ["Subscription.currency"]),
    enumModel(AppleProofPurpose.self, ["POST /api/account/apple/native request.purpose"]),
    enumModel(DeletingStatus.self, ["POST /api/account/delete 202.status"]),
    enumModel(TVClient.self, ["POST /api/auth/tv/confirm-lookup 200.client"]),
    enumModel(MessageKind.self, ["POST /api/messages request.kind"]),
]

let unknownCatchingLocations: Set<String> = Set(enumModels.filter(\.catchesUnknown).flatMap(\.locations))

private func checkEvent(_ node: JSONValue, _ at: String) {
    let branches = node["oneOf"]?.array ?? []
    let names = branches.compactMap { $0["properties"]?["name"]?["enum"]?.array?.first?.string }
    #expect(names.count == branches.count, "\(at): every branch names one event")
    #expect(Set(names) == Set(Event.Name.allCases.map(\.rawValue)), "\(at): event names differ")
    for branch in branches {
        #expect(Set(branch["properties"]?.object?.keys ?? [:].keys) == ["name", "props"], "\(at): branch keys differ")
        #expect(Set(branch["required"]?.array?.compactMap(\.string) ?? []) == ["name", "props"], "\(at): branch required differ")
        let full = Schema.sample(branch)
        #expect(decoded(Event.self, full).flatMap(json) == full, "\(at): \(full) does not round-trip")
        for key in ["name", "props"] {
            var missing = full
            missing[key] = nil
            #expect(decoded(Event.self, missing) == nil, "\(at): event without \(key) decodes")
        }
    }
    #expect(decoded(Event.self, ["name": "not_in_schema", "props": [:]]) == nil, "\(at): unknown event decodes")
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByDictionaryLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(uniqueKeysWithValues: elements))
    }
}

@Suite struct SchemaConformanceTests {
    @Test func everyShapeHasAMatchingModel() {
        #expect(Set(shapeModels.keys) == Set(Schema.shapes.keys))
        for (name, shape) in Schema.shapes {
            shapeModels[name]?(shape, name)
        }
    }

    @Test func everyRouteHasMatchingModels() {
        let routes = Schema.routes
        #expect(Set(routeModels.keys) == Set(routes.keys))
        for (id, route) in routes {
            guard let models = routeModels[id] else { continue }
            #expect((models.request != nil) == (route["request"] != nil), "\(id): request model presence")
            #expect((models.query != nil) == (route["query"] != nil), "\(id): query model presence")
            if let node = route["request"] { models.request?(node, "\(id) request") }
            if let node = route["query"] { models.query?(node, "\(id) query") }
            let responses = route["responses"]?.object ?? [:]
            #expect(Set(models.responses.keys) == Set(responses.keys), "\(id): response statuses differ")
            for (status, node) in responses {
                models.responses[status]?(node, "\(id) \(status)")
            }
        }
    }

    @Test func everyEnumHasExactlyTheSchemaCases() {
        let schemaEnums = Schema.enumLocations().filter { !$0.key.hasPrefix("POST /api/events") }
        let listed = enumModels.flatMap(\.locations)
        #expect(Set(listed) == Set(schemaEnums.keys))
        let responseShapes = Schema.responseShapes()
        for model in enumModels {
            #expect(model.cases.count == Set(model.cases).count)
            for location in model.locations {
                #expect(schemaEnums[location] == Set(model.cases), "\(location) enum differs")
            }
            // An enum the API sends back catches values added later; an enum only the app sends rejects them.
            let received = model.locations.contains { Schema.isResponse($0, responseShapes: responseShapes) }
            #expect(model.catchesUnknown == received, "\(model.locations): catches unknown values should be \(received)")
        }
    }

    @Test func deleteAccountAcceptsANullCancelInstead() throws {
        let response = try JSONDecoder().decode(DeleteAccountResponse.self, from: Data(#"{"cancel_instead":null}"#.utf8))
        #expect(response.cancelInstead == nil)
    }
}
