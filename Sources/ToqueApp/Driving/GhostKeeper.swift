import AppKit
import BrowserCore

// Ghost windows while the Mac is locked (setting `drive.ghostWhileLocked`; SPEC, "Claude's windows").
// Two things stopped Claude's pages from working then, measured 31 October 2026 (scripts/visible-check.sh):
//
// - App Nap. With no window the user can see, macOS naps the app about a minute after its last command, and
//   the ghost's page drops to one timer a second. While a ghost exists the app holds an activity that keeps
//   it out of App Nap (idle sleep is still allowed).
// - Focus. Some pages only work with it. While the screen is locked nobody can type into any app, so one ghost
//   (the one Claude acted in last) answers "key" to WebKit. Unlocking hands focus back at once (before the user
//   can type), so the user's keystrokes are never routed by it.

/// A tab's window. `keyBehindLock` makes it answer "key" (`isKeyWindow`), which is what WebKit
/// asks to decide whether the page's window is active.
final class TabWindow: NSWindow {
    var keyBehindLock = false
    override var isKeyWindow: Bool { keyBehindLock || super.isKeyWindow }
}

@MainActor
final class GhostKeeper {
    static let shared = GhostKeeper()

    /// The screen is locked: a password is needed before anyone can use the Mac.
    private(set) var locked = false
    /// The ghost Claude acted in last, which gets the focus behind a lock.
    var lastActed: Int?
    private var activity: NSObjectProtocol?
    private var started = false

    /// macOS posts "screenIsLocked" when the display sleeps or the screen saver starts, but with a
    /// delay before the password is required the session is not locked yet,
    /// and a touch of the keyboard brings the user's apps straight back. So the focus waits until the
    /// session itself says locked (checked every 15 seconds after the notice), and goes the moment
    /// "screenIsUnlocked" arrives.
    private var noticed = false
    private var watch: Task<Void, Never>?

    func start() {
        guard !started else { return }
        started = true
        locked = Self.screenLocked()
        noticed = locked
        let dnc = DistributedNotificationCenter.default()
        for (name, value) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            dnc.addObserver(forName: .init(name), object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { self.noticed = value; self.check() }
            }
        }
        refresh()
    }

    private func check() {
        watch?.cancel(); watch = nil
        locked = noticed && Self.screenLocked()
        refresh()
        guard noticed, !locked else { return }
        watch = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }
            self?.check()
        }
    }

    static func screenLocked() -> Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (d["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    }

    /// Brings the activity and the focus up to date: on a ghost made or ended, a lock, an unlock, a
    /// setting change, an action in a ghost.
    func refresh() {
        let on = Settings.bool("drive.ghostWhileLocked")
        let ghosts = Browser.shared.tabs.values.filter { $0.ghost }
        if on, !ghosts.isEmpty {
            if activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
                                                                 reason: "Claude's ghost windows keep drawing")
            }
        } else if let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
        let focused = on && locked ? (ghosts.first { $0.id == lastActed } ?? ghosts.max { $0.id < $1.id }) : nil
        // Resign before the next one becomes key, as AppKit orders it.
        let windows = Browser.shared.tabs.values.compactMap { t in (t.window as? TabWindow).map { (t, $0) } }
        for (t, w) in windows where w.keyBehindLock && t !== focused { setKey(false, t, w) }
        if let t = focused, let w = t.window as? TabWindow, !w.keyBehindLock { setKey(true, t, w) }
    }

    private func setKey(_ key: Bool, _ t: Tab, _ w: TabWindow) {
        w.keyBehindLock = key
        if key, w.firstResponder !== t.webView { w.makeFirstResponder(t.webView) }
        // WebKit listens for these (for every window) and asks the window again.
        NotificationCenter.default.post(name: key ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification, object: w)
    }
}
