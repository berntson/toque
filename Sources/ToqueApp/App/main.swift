import AppKit
import BrowserCore
import Extras
#if BOLT_ONS
import BoltOns
#endif

// Toque: a WebKit browser the user uses and Claude drives with `toque`.
// Started normally it restores the last session. Started by `toque` (--background) it has no Dock
// icon and no windows until the user opens it; Claude's tabs live in hidden windows meanwhile.

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    let control = ControlServer()
    /// The windows of the last run are back.
    private var ready = false

    func applicationDidFinishLaunching(_ note: Notification) {
        // A write to a connection the other side has closed (a socket, a child's pipe, stdout of a
        // `toque` that already exited) must fail with EPIPE, not end the browser (exit 141, 2 Nov 2026).
        signal(SIGPIPE, SIG_IGN)
        // `toque relaunch` started this run: put back what the last one had, as it was.
        // So does a plain start just after a relaunch whose new run never came up (hopper#2283).
        let relaunch = CommandLine.arguments.contains("--relaunch") ? Relaunch.load() : Relaunch.unfinished()
        // The keep-alive job (net.berntson.toque-keepalive) while the app is closed: unseen, then quits.
        let once = relaunch == nil && CommandLine.arguments.contains("--keepalive-once")
        let background = once || (relaunch?.background ?? CommandLine.arguments.contains("--background"))
        NSApp.setActivationPolicy(background ? .accessory : .regular)
        NSApp.mainMenu = Menus.build(target: self)
        HangWatch.start()
        // Session cookies (many single sign-ons) go back before any tab loads.
        Task { @MainActor in
            await SessionCookies.restore()
            SessionCookies.watch()
            await SessionCookies.save()
            Browser.shared.start(background: background, restore: relaunch == nil)
            Look.applyHat()
            if let relaunch { Relaunch.restore(relaunch) }
            ready = true
            KeepAlive.start()
            control.start()
            ControlServer.startIdleQuit()
            LockMenu.shared.start()
            #if BOLT_ONS
            Task.detached { if BoltOns.appStarted() { await MainActor.run { LockMenu.shared.refresh() } } }
            #endif
            if once { await KeepAlive.once() }
            if !background && (relaunch?.active ?? true) { NSApp.activate() }
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        Menus.validate(item, Browser.shared.tab(for: NSApp.keyWindow) ?? Browser.shared.frontTab)
    }

    /// Menu items and toolbar buttons from the command table.
    @objc func runCommand(_ sender: Any?) {
        let tag = (sender as? NSMenuItem)?.tag ?? (sender as? NSToolbarItem)?.tag ?? 0
        guard let c = UICommands.command(tag: tag) else { return }
        // ⌘W in Settings closes Settings, not the tab behind it.
        if c.id == "tab.close" || c.id == "window.close", let k = NSApp.keyWindow, Browser.shared.tab(for: k) == nil, k.styleMask.contains(.closable) {
            k.performClose(nil)
            return
        }
        let toolbarTab = (sender as? NSToolbarItem).flatMap { item in Browser.shared.tabs.values.first { $0.window.toolbar === item.toolbar } }
        c.run(toolbarTab ?? Browser.shared.tab(for: NSApp.keyWindow) ?? Browser.shared.frontTab)
    }

    /// The user opens the app (Finder, Spotlight, the Dock). If Claude started it in the background,
    /// the user's own session comes back; Claude's hidden windows stay hidden either way.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // A `toque` run while the app starts makes macOS ask this too: no empty window for it (hopper#2474).
        guard ready else { return true }
        let b = Browser.shared
        if b.background {
            b.background = false
            NSApp.setActivationPolicy(.regular)
            if !(Settings.bool("session.restore") && b.restoreSession()) { b.newWindow(url: b.startURL, show: true) }
            NSApp.activate()
        } else if !b.windows.contains(where: b.isUsers),
                  !app.windows.contains(where: { $0.isVisible && b.tab(for: $0) == nil && $0.styleMask.contains(.titled) }) {
            // Not `hasVisibleWindows`: AppKit counts Claude's see-through ghosts.
            b.newWindow(url: b.startURL, show: true)
        }
        return true
    }

    /// Links opened from other apps (when this is the default browser) or `open -a`: in the user's
    /// front window, or a new one, never in Claude's hidden windows.
    func application(_ app: NSApplication, open urls: [URL]) {
        let b = Browser.shared
        for url in urls {
            if let front = b.frontTab { b.reveal(b.newTab(url: url, beside: front, select: true)) }
            else { b.newWindow(url: url, show: true) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }

    /// The session is saved before anything closes; window closes after this do not save it.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Browser.shared.saveSession()
        SessionCookies.write()
        Browser.shared.quitting = true
        return .terminateNow
    }

    func applicationWillTerminate(_ note: Notification) {
        if !Browser.shared.quitting { Browser.shared.saveSession() }
        control.stop()
    }
}

#if BOLT_ONS
BoltOns.install()
#endif
LoginStore.useKeychain()

MainActor.assumeIsolated {
    Extras.install()
    PageReports.changed = { Browser.shared.pages.notify(["extensions"]) }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
