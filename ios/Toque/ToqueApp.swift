import BrowserCore
import CloudSync
import SwiftUI
import UserNotifications

// Toque for iPhone: the Mac browser's core (blocking, dark pages, bookmarks, history, settings) with a
// window made for a hand. docs/IPHONE.md says what is where.

/// Tabs come back only once iOS has started the app. A web view made before that (in the App's `init`) has
/// gestures UIKit never registered, and the first touch on its page ends the app (hopper#2485).
final class Launch: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ a: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Phone.shared.start()
        UNUserNotificationCenter.current().delegate = self
        return true
    }
    /// A tapped "sent from your Mac": the app comes forward, and opens what waits as it does (`Phone.openSent`).
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async { await Phone.shared.openSent() }
}

@main
struct ToqueApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var phone = Phone.shared

    @UIApplicationDelegateAdaptor(Launch.self) private var launch

    var body: some Scene {
        WindowGroup {
            BrowserScreen()
                .environment(phone)
                .preferredColorScheme(["light": .light, "dark": .dark][phone.appearance])
                .onOpenURL { phone.open(external: $0) }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { a in a.webpageURL.map { phone.open(external: $0) } }
        }
        .onChange(of: phase) {
            if phase == .active { phone.content.updateIfOld(); phone.openSent(); Syncer.shared.fetch() } else { phone.save() }
        }
    }
}
