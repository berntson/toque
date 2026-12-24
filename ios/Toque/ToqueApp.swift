import BrowserCore
import SwiftUI

// Toque for iPhone: the Mac browser's core (blocking, dark pages, bookmarks, history, settings) with a
// window made for a hand. docs/IPHONE.md says what is where.

@main
struct ToqueApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var phone = Phone.shared

    init() { Phone.shared.start() }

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
