import Foundation
import Testing
@testable import FloowKit

@Test func baseURLIsTheProductionHostOverHTTPS() {
    #expect(API.baseURL.scheme == "https")
    #expect(API.baseURL.host == "app.floowstatestudio.com")}

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

private let classFields = #""id":"c-1","title":"Morning flow","type":"body_intelligence","body_area":"Spine","duration_s":1800,"kit":null,"published_at":1797000000000"#

@Test func aClassCarriesItsPicture() throws {
    let still = "https://app.floowstatestudio.com/thumbs/spine-and-ribs.jpg"
    let list = try decode(ClassesResponse.self, #"{"classes":[{\#(classFields),"thumb_url":"\#(still)"}]}"#)
    #expect(list.classes.first?.thumbURL == URL(string: still))
    let detail = try decode(ClassDetail.self, #"{\#(classFields),"description":null,"series_ids":[],"thumb_url":"\#(still)"}"#)
    #expect(detail.thumbURL == URL(string: still))
}

/// An API from before class pictures sends no thumb_url: the class still shows, with no picture.
@Test func aClassListFromBeforePicturesDecodes() throws {
    let list = try decode(ClassesResponse.self, #"{"classes":[{\#(classFields)}]}"#)
    #expect(list.classes.map(\.id) == ["c-1"])
    #expect(list.classes.first?.thumbURL == nil)
    let detail = try decode(ClassDetail.self, #"{\#(classFields),"description":null,"series_ids":[]}"#)
    #expect(detail.thumbURL == nil)
}

@Test func practiceProgressSaysWhetherEachClassIsFinished() throws {
    let practice = try decode(Practice.self, #"{"history":[],"saved":[],"progress":[{"class_id":"c-1","position_ms":754000,"finished":false},{"class_id":"c-2","position_ms":2700000,"finished":true}]}"#)
    #expect(practice.progress.map(\.finished) == [false, true])
}

@Test func continueNeedsASavedPlaceOfASecondInAClassNotFinished() {
    #expect(!ClassProgress.continues(fromMs: 999, finished: false))
    #expect(ClassProgress.continues(fromMs: 1000, finished: false))
    #expect(!ClassProgress.continues(fromMs: 754_000, finished: true))
    #expect(!ClassProgress.continues(fromMs: nil, finished: false))
    // An older API sends no finished flag: the saved place alone decides
    #expect(ClassProgress.continues(fromMs: 1000, finished: nil))
    #expect(!ClassProgress.continues(fromMs: 999, finished: nil))
}

/// An API from before the finished flag sends progress without it: not known, rather than not finished.
@Test func practiceProgressFromBeforeFinishedDecodesAsNotKnown() throws {
    let practice = try decode(Practice.self, #"{"history":[],"saved":["c-1"],"progress":[{"class_id":"c-1","position_ms":754000}]}"#)
    #expect(practice.progress.map(\.positionMs) == [754_000])
    #expect(practice.progress.first?.finished == nil)
}
