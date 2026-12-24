import BrowserCore
import SwiftUI

// Toque for iPhone: the Mac browser's core (blocking, dark pages, bookmarks, history, settings) with a
// window made for a hand. docs/IPHONE.md says what is where.

/// Tabs come back only once iOS has started the app. A web view made before that (in the App's `init`) has
/// gestures UIKit never registered, and the first touch on its page ends the app (hopper#2485).
final class Launch: NSObject, UIApplicationDelegate {
    func application(_ a: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Phone.shared.start()
        return true
    }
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
            if phase == .active { phone.content.updateIfOld() } else { phone.save() }
        }
    }
}
