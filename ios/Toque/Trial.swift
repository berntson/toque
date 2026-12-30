#if DEBUG
import BrowserCore
import CloudSync
import SwiftUI
import WebKit

// Drives a debug build from the Mac, for scripts/ios-check.sh: TOQUE_TRIAL names a file of steps, one a
// line, and what they give goes to that file + ".out". A build for a phone has none of this.
//
//   open URL | private URL | bring FILE | show SCREEN | hide | edit | reader | tab N | new | safari | compile | sync | devices | send | count | run COMMAND | reload | place | top | focus SELECTOR
//   eval JS | until JS (waits for something true, 15 s) | download (waits for the last one) | sleep SECONDS

@MainActor enum Trial {
    static func start() {
        guard let f = ProcessInfo.processInfo.environment["TOQUE_TRIAL"], let steps = try? String(contentsOfFile: f, encoding: .utf8) else { return }
        Task {
            // Not before the lists are in place.
            while Phone.shared.content.ready == 0 || Phone.shared.content.working { try? await Task.sleep(for: .milliseconds(100)) }
            var out = ""
            for line in steps.split(separator: "\n").map(String.init) {
                let cut = line.firstIndex(of: " ") ?? line.endIndex
                let r = await step(String(line[..<cut]), line[cut...].trimmingCharacters(in: .whitespaces))
                out += r.replacingOccurrences(of: "\n", with: "\\n") + "\n"
            }
            try? out.write(toFile: f + ".out", atomically: true, encoding: .utf8)
        }
    }

    private static func step(_ verb: String, _ rest: String) async -> String {
        let phone = Phone.shared
        switch verb {
        case "open", "private":
            guard let u = URL(string: rest) else { return "no address" }
            if verb == "private" { phone.newTab(u, isPrivate: true) } else { phone.open(external: u) }
            return await loaded()
        case "place":   // where the page is, and whether its picture was taken there
            guard let w = phone.tab?.web else { return "no page" }
            let before = phone.tab?.picture
            phone.tab?.snap()
            return "\(w.isHidden ? "hidden" : "shown"), \(phone.tab?.picture === before ? "no picture" : "picture")"
        case "top":   // how far the page's top is from the bottom of the clock, in points, and what makes it so
            guard let w = phone.tab?.web else { return "no page" }
            let v = w.scrollView
            return "off \(Int((v.contentOffset.y + v.adjustedContentInset.top).rounded())), inset \(Int(v.adjustedContentInset.top)) of \(Int(w.window?.safeAreaInsets.top ?? -1)), offset \(Int(v.contentOffset.y)), bottom \(Int(v.adjustedContentInset.bottom)), frame \(Int(w.frame.minY)) \(Int(w.frame.height)), content \(Int(v.contentSize.height))"
        case "focus":   // the field a selector names, with the keyboard, as a tap would
            phone.tab?.web?.becomeFirstResponder()
            return await ask("(document.querySelector('\(rest)').focus(), 'focused')")
        case "reload": phone.tab?.reload(); return await loaded()
        case "bring": phone.bringIn(URL(fileURLWithPath: rest)); return phone.message ?? ""
        case "show": phone.screen = .init(rawValue: rest)
        case "hide": phone.screen = nil; phone.editing = false
        case "edit": phone.editing = true
        case "reader": phone.tab?.toggleReader(); try? await Task.sleep(for: .seconds(1))
        case "new": phone.newTab()
        case "tab": Int(rest).map { phone.show(phone.tabs[$0]) }; return phone.tab?.url?.absoluteString ?? "start page"
        case "sleep": try? await Task.sleep(for: .seconds(Double(rest) ?? 1))
        case "safari":   // waits for Safari to take the lists; what it refused
            try? await Task.sleep(for: .seconds(1))
            for _ in 0..<300 where phone.content.safariSaid == nil { try? await Task.sleep(for: .milliseconds(100)) }
            return phone.content.safariSaid.map { $0.isEmpty ? "\(phone.content.taken.count) blockers told" : $0 } ?? "never told"
        case "compile":   // the files Safari is given, through WebKit's own compiler
            try? await Task.sleep(for: .seconds(1))
            let dir = Blocklists.dir.appendingPathComponent("safari"), names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
            var ok = 0, off = 0
            for n in names {
                guard let s = try? String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8) else { continue }
                if s.contains("off\\\\.example\\\\.com") { off += 1 }
                do { _ = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "trial", encodedContentRuleList: s); ok += 1 } catch { return "\(n): \(error)" }
            }
            try? await WKContentRuleListStore.default().removeContentRuleList(forIdentifier: "trial")
            return "\(ok) sound, \(off) let off.example.com"
        case "sync": do { return try await Syncer.shared.now() } catch { return "\(error)" }
        case "devices": return Syncer.shared.devices.map { "\($0.name): " + $0.tabs.map(\.url).joined(separator: " ") }.joined(separator: "; ")
        case "send": if let t = phone.tab, let d = Syncer.shared.devices.first { phone.send(t, to: d) }; return phone.message ?? "nobody to send to"
        case "count": return "\(phone.tabs.count) tabs, \(Syncer.shared.pages.count) sent here waiting, \(UIApplication.shared.applicationState == .active ? "in front" : "not in front")"
        case "run":
            do { return try await RunCommand.run(rest) } catch { return "error: \(error)" }
        case "eval": return await ask(rest)
        case "until":
            for _ in 0..<150 { let r = await ask(rest); if !["", "0", "false", "null", "error"].contains(r) { return r }; try? await Task.sleep(for: .milliseconds(100)) }
            return "never"
        case "download":
            for _ in 0..<150 { if let d = phone.downloads.items.last, d.state != "active" { return "\(d.name) \(d.state)" }; try? await Task.sleep(for: .milliseconds(100)) }
            return "never"
        default: return "no such step: \(verb)"
        }
        return "ok"
    }

    private static func loaded() async -> String {
        try? await Task.sleep(for: .milliseconds(150))
        for _ in 0..<200 where Phone.shared.tab?.loading == true { try? await Task.sleep(for: .milliseconds(100)) }
        return Phone.shared.tab?.failure?.text ?? Phone.shared.tab?.url?.absoluteString ?? ""
    }

    private static func ask(_ js: String) async -> String {
        guard let w = Phone.shared.tab?.web else { return "" }
        do { return try await w.callAsyncJavaScript("return await (\(js))", contentWorld: .page).map { "\($0)" } ?? "null" } catch { return "error" }
    }
}
#endif
