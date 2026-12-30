import AppKit
import BrowserCore
import WebKit

// A page that starts a download by itself is asked about, once for each site (hopper#2579). A download the user
// clicked for, or whose address the user opened, starts as ever, and so do those in Claude's tabs, whose commands
// say that one began. The answer is the site's `downloads` setting: Allow is kept, a no lasts until the next page.

extension Tab {
    /// How long after a click or key in the page a download still counts as asked for: a file made on the spot takes a while.
    static let askedFor: TimeInterval = 30

    /// Whether the user clicked or pressed a key in the page that shows (or that opened this empty pop-up), just now.
    var pageClicked: Bool { lastRealInput > pageCame && Date().timeIntervalSince(lastRealInput) < Tab.askedFor }

    /// `opened`: the user or a command asked for this address, and no page has come of it yet.
    func maySave(_ name: String?, site: String, opened: Bool, answer: @escaping @MainActor (Bool) -> Void) {
        let kept = site.isEmpty ? nil : browser.content.siteValue(site, "downloads", in: self)
        let byClaude = lastMadeInput > pageCame && Date().timeIntervalSince(lastMadeInput) < Tab.askedFor
        if kept == "deny", !opened, !pageClicked, !byClaude { answer(false); return }
        // With `downloads.ask` on, the panel that asks where to save is the question.
        if kept == "allow" || opened || pageClicked || owner == "claude" || currentDriver == "claude" || downloadFolder != nil || Settings.bool("downloads.ask") { answer(true); return }
        if refusedFiles { answer(false); return }
        fileAnswers.append(answer)
        fileQuestion = fileQuestion ?? (site, name)
        askToSave()
    }

    /// Puts the question on the window. A tab behind another waits until it is looked at: the sheet would bring it forward.
    func askToSave() {
        guard let (site, name) = fileQuestion, !askingToSave, window.isShown else { return }
        if !site.isEmpty, browser.content.siteValue(site, "downloads", in: self) == "allow" { answerFiles(true); return }   // allowed in another tab since
        askingToSave = true
        let alert = NSAlert()
        alert.messageText = "Allow \(site.isEmpty ? "this page" : site) to download files?"
        if let name, !name.isEmpty { alert.informativeText = "It started to download “\(name)” by itself." }
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don't Allow")
        // Nobody clicked for this sheet, so it must not take a Return meant for the page.
        alert.buttons[0].keyEquivalent = ""
        alert.window.preventsApplicationTerminationWhenModal = false   // a page's question never keeps the app from quitting
        alert.beginSheetModal(for: window) { r in
            MainActor.assumeIsolated {
                let ok = r == .alertFirstButtonReturn
                if ok, !site.isEmpty { self.browser.content.setSite(self, site, key: "downloads", value: "allow", actor: Person.id) }
                self.answerFiles(ok)
            }
        }
        // files-check.sh: the sites the user says yes to, in a scratch copy only.
        if Live.byHand, let yes = ProcessInfo.processInfo.environment["\(Brand.env)_TEST_ANSWER"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { alert.buttons[yes.split(separator: " ").contains(Substring(site)) ? 0 : 1].performClick(nil) }
        }
    }

    /// Answers every download waiting on the question. WebKit ends the app over one never answered, so a closing tab says no.
    func answerFiles(_ ok: Bool) {
        let all = fileAnswers
        fileAnswers = []; fileQuestion = nil; askingToSave = false
        if !ok { refusedFiles = true }
        for a in all { a(ok) }
        if !ok, emptyPopup, !all.isEmpty { DispatchQueue.main.async { self.window.close() } }
    }
}
