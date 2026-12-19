import SwiftUI

@main
struct WristBrowserApp: App {
    @State private var store = BrowserStore.shared

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                BrowserView()
            }
            .environment(store)
        }
    }
}
