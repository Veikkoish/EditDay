import SwiftUI

@main
struct EditDayApp: App {
    init() {
        SnapshotMode.runIfRequested()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
