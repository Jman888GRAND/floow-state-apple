import FloowKit
import SwiftUI

@main
struct FloowTVApp: App {
    var body: some Scene {
        WindowGroup {
            Text(API.baseURL.absoluteString)
        }
    }
}
