import AppKit
import BrowserCore

// The code a site just sent by email or text, offered under the field that asks for it (hopper#1928). A real
// click in the field looks at the last ten minutes' messages (MessageCodes, through a bolt-on) and keeps
// looking for two minutes while the field stays empty, since the message is often still on its way. Only the
// user's click on the offer fills it, and nothing is sent. The offer always says who the message is from: a
// page posing as another site can ask for that site's code. Claude's way is `toque signin code`.

extension Tab {
    /// A real click on a code field, at `field` in the page.
    func codeFieldClicked(host: String, field: CGRect) {
        guard MessageCodes.source != nil, Settings.bool("logins.messageCodes") else { return }
        codeWait += 1
        let mine = codeWait
        Task {
            for i in 0..<24 {
                let found = await Task.detached { MessageCodes.recent(host: host, refresh: i % 2 == 0) }.value
                guard codeWait == mine, secureHost == host, signInSheet == nil else { return }
                if !found.isEmpty { showCodeMenu(found, host: host, field: field); return }
                try? await Task.sleep(for: .seconds(5))
                guard codeWait == mine else { return }
            }
        }
    }

    private func showCodeMenu(_ codes: [MessageCode], host: String, field: CGRect) {
        let rows = codes.prefix(3).map { c in
            (title: c.code.count == 6 ? c.code.prefix(3) + " " + c.code.suffix(3) : c.code, detail: "From \(c.from) by \(c.by), \(Self.since(c.at))")
        }
        place(LoginMenu(codes: rows.map { (String($0.title), $0.detail) }) { [weak self] i in
            guard let self else { return }
            self.closeLoginMenu()
            Task { self.window.subtitle = await self.putCode(codes[i].code, on: host) ?? Tab.pageChanged }
        }, under: field)
    }

    private static func since(_ at: Date) -> String {
        let min = Int(Date().timeIntervalSince(at) / 60)
        return min < 1 ? "just now" : min == 1 ? "a minute ago" : "\(min) minutes ago"
    }

    /// `toque signin code [fill] [--wait]`. Says who sent a code, never the code; fills only one that is this site's own.
    func claudeCode(fill: Bool, wait: Int) async throws -> String {
        guard let host = secureHost else { throw CoreError("code works only on an https page") }
        guard MessageCodes.source != nil else { throw CoreError("nothing here can read messages (docs/BOLT-ONS.md)") }
        let until = Date().addingTimeInterval(Double(min(max(wait, 0), 300)))
        while true {
            let found = await Task.detached { MessageCodes.recent(host: host, refresh: true) }.value
            guard secureHost == host else { throw CoreError(Tab.pageChanged) }
            if let c = found.first(where: \.fits) {
                let who = "from \(c.from) by \(c.by), \(Self.since(c.at))"
                guard fill else { return "a \(c.code.count)-digit code \(who); toque signin code fill puts it in the page" }
                guard let said = await putCode(c.code, on: host), said.hasPrefix("Filled") else { throw CoreError("no empty code field on this page; the code \(who) was not filled") }
                window.subtitle = "Claude filled a code from \(c.from)"
                return "filled the code \(who); nothing submitted"
            }
            guard Date() < until else {
                throw CoreError(found.isEmpty ? "no code has come in the last ten minutes" : "no code for \(host) has come; the newest is from \(found[0].from) by \(found[0].by), which does not name this site, so it was not filled")
            }
            try? await Task.sleep(for: .seconds(4))
        }
    }
}
