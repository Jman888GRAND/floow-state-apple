import FloowKit
import SwiftUI

@main
struct FloowPhoneApp: App {
    var body: some Scene {
        WindowGroup {
            Text(API.baseURL.absoluteString)
        }
    }
}
