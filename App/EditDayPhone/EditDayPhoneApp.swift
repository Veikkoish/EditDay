import SwiftUI
import UIKit

@main
struct EditDayPhoneApp: App {
    @UIApplicationDelegateAdaptor(PhoneDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            PhoneView(model: .shared)
                .task {
                    #if DEBUG
                        if PhoneDebug.run(.shared) { return }
                    #endif
                    PhoneModel.shared.start()
                }
                .onChange(of: phase) { _, now in
                    if now == .active { PhoneModel.shared.opened() } else if now == .background { PhoneModel.shared.slept() }
                }
        }
        .backgroundTask(.appRefresh(PhoneBackground.refresh)) { await PhoneModel.shared.wokenToLook() }
    }
}

final class PhoneDelegate: NSObject, UIApplicationDelegate {
    /// iOS wakes the app when the parts it was sending have arrived, also when the app was not running.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        PhoneModel.shared.woken(completionHandler)
    }
}
