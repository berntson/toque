import AppKit
import BrowserCore

// The control channel (App Kit rule 4): a Unix socket, owner-only, in Application Support. Each
// connection sends one JSON line {"cmd", "args", "options", "flags"} and gets one back
// {"ok", "json", "text"} or {"ok": false, "error"}. `toque` is the client.

final class ResultBox: @unchecked Sendable { var value = "" }

@MainActor
final class ControlServer {
    private var fd: Int32 = -1

    func start() {
        Paths.ensure()
        let path = Paths.socket
        unlink(path)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            _ = path.utf8CString.withUnsafeBytes { memcpy(raw.baseAddress!, $0.baseAddress!, min($0.count, raw.count - 1)) }
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 16) == 0 else {
            NSLog("\(Brand.name): control socket failed: \(String(cString: strerror(errno)))")
            return
        }
        chmod(path, 0o600)
        let listener = fd
        Thread.detachNewThread {
            while true {
                let conn = accept(listener, nil, nil)
                if conn < 0 {
                    // Only a closed socket (`stop`) ends the loop. A caller that gave up before it was
                    // accepted (ECONNABORTED), a signal, or running out of descriptors used to end it
                    // too, leaving the socket open but unanswered: connections queued until the
                    // backlog filled, then every `toque` got "connection refused" while the app ran
                    // on (hopper#1987).
                    let e = errno
                    if e == EBADF || e == EINVAL || e == ENOTSOCK { break }
                    NSLog("\(Brand.name): control socket accept failed: \(String(cString: strerror(e))); still listening")
                    if e == EMFILE || e == ENFILE || e == ENOBUFS || e == ENOMEM { usleep(200_000) }
                    continue
                }
                Thread.detachNewThread { ControlServer.serve(conn) }
            }
        }
    }

    func stop() {
        if fd >= 0 { close(fd) }
        unlink(Paths.socket)
    }

    nonisolated private static func serve(_ conn: Int32) {
        // A `toque` that gave up (Ctrl-C, a timeout) has closed its end; writing the reply must
        // fail quietly, not raise SIGPIPE, which would end the whole browser.
        var on: Int32 = 1
        setsockopt(conn, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while !data.contains(0x0A) {
            let n = read(conn, &buf, buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        let box = ResultBox()
        let done = DispatchSemaphore(value: 0)
        let request = data
        let asked = Date()
        Task { @MainActor in
            // The app was busy and the caller has given up and gone: running it now would do late,
            // and after a retry twice, what it was told had failed.
            var p = pollfd(fd: conn, events: 0, revents: 0)
            if Date().timeIntervalSince(asked) < 5 || poll(&p, 1, 0) == 0 || p.revents & Int16(POLLHUP) == 0 {
                box.value = await ControlServer.handle(request)
            }
            done.signal()
        }
        done.wait()
        let out = Array((box.value + "\n").utf8)
        _ = out.withUnsafeBytes { write(conn, $0.baseAddress, $0.count) }
        close(conn)
    }

    /// When the last command arrived, for the idle timeout of scratch instances.
    static var lastCommand = Date()

    /// A scratch instance (TOQUE_HOME set) quits after TOQUE_IDLE_MINUTES (default 30) without a
    /// command, so a forgotten test run does not linger looking like the user's Toque (Hopper #572).
    /// The user's own instance never has this.
    static func startIdleQuit() {
        let env = ProcessInfo.processInfo.environment
        guard !(env["\(Brand.env)_HOME"] ?? "").isEmpty else { return }
        let minutes = Double(env["\(Brand.env)_IDLE_MINUTES"] ?? "") ?? 30
        guard minutes > 0 else { return }
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard Date().timeIntervalSince(lastCommand) > minutes * 60 else { return }
                Task { @MainActor in
                    await SessionCookies.save()
                    NSApp.terminate(nil)
                }
            }
        }
    }

    /// Whether the code running now serves a command from `toque`.
    @TaskLocal static var fromAgent = false

    /// The name of the control a command is for, read before it runs: a click may take the control away. Never its value.
    private static func control(_ cmd: String, _ a: Args) async -> String? {
        let b = Browser.shared, at = cmd == "type" ? a[1] : ["click", "jsclick", "choose"].contains(cmd) ? a[0] : nil
        guard let at, Double(at) == nil || a.positional.count < 2 || cmd != "click",
              let t = a.options["tab"] == "front" ? b.frontTab : (a.options["tab"].flatMap(Int.init) ?? b.targetID(a)).flatMap({ b.tabs[$0] }),
              t.dialog == nil, t.unanswered.isEmpty, let f = try? await Drive.frame(t, a) ?? .some(nil) else { return nil }
        return try? await Drive.call(t, Locate.library + "\nreturn (__toque.name(__toque.one(loc, nth)) || '').replace(/\\s+/g, ' ').trim().slice(0, 80)", ["loc": at, "nth": a.options["nth"] ?? ""], frame: f?.info) as? String
    }

    /// One line in the user's record of what Claude did.
    private static func note(_ cmd: String, _ a: Args, _ what: String?, _ error: Error? = nil) async {
        let b = Browser.shared, t = a.options["tab"] == "front" ? b.frontTab : (a.options["tab"].flatMap(Int.init) ?? b.targetID(a)).flatMap { b.tabs[$0] }
        var a = a
        // What went into a page showing a password or a secret is not kept, only that something did.
        if ["type", "fill", "key"].contains(cmd), let t, !a.positional.isEmpty {
            var secret = await t.passwordIsFilled()
            if !secret { secret = await t.secretIsShown() }
            if secret { a.positional = ["(not kept)"] }
        }
        ActionLog.add(cmd, a, page: t?.webView.url?.absoluteString, what: what, tab: t?.id, hidden: t?.isPrivate == true || a.flags.contains("private"),
                      error: error.map { ($0 as? CoreError)?.message ?? "\($0)" })
        b.pages.notify(["actions"])
    }

    private static func handle(_ data: Data) async -> String {
        lastCommand = Date()
        var reply: [String: Any]
        do {
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any], let cmd = obj["cmd"] as? String else {
                throw CoreError("bad request")
            }
            if cmd == "changed" {
                Browser.shared.changed(obj["topics"] as? [String] ?? [])
                reply = ["ok": true, "json": true, "text": ""]
            } else {
                if AgentStop.on { throw AgentStop.error }
                let a = Args(dictionary: obj), what = await control(cmd, a)
                do {
                    let r = try await $fromAgent.withValue(true) { try await Live.run(cmd, a) }
                    await note(cmd, a, what)
                    if AgentStop.on { throw AgentStop.error }   // stopped meanwhile: the caller hears it now, not at its next command
                    return JSON.string(["ok": true, "json": r.json, "text": r.text], pretty: false)
                } catch { await note(cmd, a, what, error); throw error }
            }
        } catch let e as CoreError {
            reply = ["ok": false, "error": e.message]
        } catch {
            reply = ["ok": false, "error": "\(error)"]
        }
        return JSON.string(reply, pretty: false)
    }
}
