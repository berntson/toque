import AppKit
import BrowserCore
import WebKit

// Addresses that belong to another app (zoommtg:, mailto:, slack:, …). A page can go to one by itself, and
// can fake a click on a link, so the user is asked before the app opens, with what goes to it chosen by the
// page (hopper#2576). "Always" keeps the kind of address in the site's `apps` setting.

extension Tab {
    /// `asked`: the user typed the address, or `toque open` was given it.
    func offerApp(_ url: URL, scheme: String, for action: WKNavigationAction, asked: Bool) {
        let link = action.navigationType == .linkActivated
        let clicked = link && Date().timeIntervalSince(lastRealInput) < 1.5
        let claudeClicked = link && Date().timeIntervalSince(lastMadeInput) < 5
        // An embedded frame (an advert) needs a real click even to ask.
        guard action.targetFrame?.isMainFrame != false || clicked || claudeClicked else { return }
        let from = (action.sourceFrame as WKFrameInfo?)?.securityOrigin.host.lowercased() ?? ""
        let site = from.isEmpty ? host : from
        let kept = site.isEmpty ? "" : browser.content.siteValue(site, "apps", in: self) ?? ""
        let app = NSWorkspace.shared.urlForApplication(toOpen: url)
        // Without one macOS puts a dialog on the screen, which a hidden tab must not do.
        if hiddenClaude, app == nil { stoppedApp = ("another app, but this Mac has none for it,", scheme, site); return }
        // A click on an email address starts a message, as in Safari.
        if asked || (clicked && scheme == "mailto") || kept.split(separator: " ").contains(Substring(scheme)) || (hiddenClaude && claudeClicked) {
            openApp(url)
            return
        }
        guard let app else {
            if clicked { openApp(url) }   // macOS says that no app opens it
            return
        }
        let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
        // Nobody would see the question, or it would bring a tab in the background to the front; a command
        // says it instead (Live.stopped).
        if hiddenClaude || !window.isShown { stoppedApp = (name, scheme, site); return }
        guard !askingApp, clicked || !refusedApps.contains(scheme) else { return }
        askingApp = true
        let alert = NSAlert()
        alert.messageText = "Allow \(site.isEmpty ? "this page" : site) to open “\(name)”?"
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don't Allow")
        // A sheet nobody clicked for must not take a Return meant for the page.
        if !clicked { alert.buttons[0].keyEquivalent = "" }
        if !site.isEmpty { alert.showsSuppressionButton = true; alert.suppressionButton?.title = "Always allow on this site" }
        alert.window.preventsApplicationTerminationWhenModal = false   // a page's question never keeps the app from quitting
        alert.beginSheetModal(for: window) { r in
            MainActor.assumeIsolated {
                self.askingApp = false
                if r == .alertFirstButtonReturn {
                    if alert.suppressionButton?.state == .on {
                        self.browser.content.setSite(self, site, key: "apps", value: (kept.split(separator: " ") + [Substring(scheme)]).joined(separator: " "), actor: Person.id)
                    }
                    self.openApp(url)
                } else { self.refusedApps.insert(scheme) }
                if self.emptyPopup { self.window.close() }
            }
        }
    }

    /// From a hidden tab of Claude's the other app opens behind.
    private func openApp(_ url: URL) {
        let how = NSWorkspace.OpenConfiguration()
        how.activates = !hiddenClaude
        NSWorkspace.shared.open(url, configuration: how)
        if emptyPopup { DispatchQueue.main.async { self.window.close() } }
    }
}

extension Tab {
    /// WebKit's full-page warning while it covers the page: a deceptive site, or one without https.
    /// Its heading, or nil. Not part of the page, so page scripts and `takeSnapshot` see what is under it.
    var warning: String? {
        guard let v = warningView else { return nil }
        func texts(_ v: NSView) -> [String] { v.subviews.flatMap { [($0 as? NSTextField)?.stringValue ?? ($0 as? NSTextView)?.string ?? ""] + texts($0) } }
        return texts(v).first { !$0.isEmpty } ?? "Warning"
    }
    var warningView: NSView? { webView.subviews.first(where: Tab.isWarning) }
    static func isWarning(_ v: NSView) -> Bool { NSStringFromClass(type(of: v)).contains("WarningView") }
}
