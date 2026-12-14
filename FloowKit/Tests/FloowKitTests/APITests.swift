import Foundation
import Testing
@testable import FloowKit

@Test func baseURLIsTheProductionHostOverHTTPS() {
    #expect(API.baseURL.scheme == "https")
    #expect(API.baseURL.host == "app.floowstatestudio.com")}
