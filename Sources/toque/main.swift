import BrowserCore
#if BOLT_ONS
import BoltOns
#endif
import Hats
import AppKit
import Foundation

// toque: the browser's command line. Data commands run here, with the app closed or open (and tell a
// running app what changed). Live commands go to the app over its control socket; if it is not
// running it starts in the background, with no window brought forward.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((Brand.cli + ": " + message + "\n").utf8))
    exit(1)
}

/// Why the last `connect` failed: ECONNREFUSED with the socket file there means an app that holds
/// the socket but does not answer, not one that is closed (hopper#1987).
var lastConnectError: Int32 = 0

func connect() -> Int32? {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let path = Paths.socket
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        _ = path.utf8CString.withUnsafeBytes { memcpy(raw.baseAddress!, $0.baseAddress!, min($0.count, raw.count - 1)) }
    }
    let ok = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    if ok == 0 { return fd }
    lastConnectError = errno
    close(fd)
    return nil
}

/// One request, one reply, over the socket. A reply that doesn't come within `timeout` seconds
/// ends the call with an error rather than blocking forever (hopper#338): the app may be busy on
/// a loaded Mac or stuck, and the caller should hear so.
/// With `optional`, no answer in time is nil instead.
func send(_ request: [String: Any], to fd: Int32, timeout: Double = 120, optional: Bool = false) -> [String: Any]? {
    let data = (try? JSONSerialization.data(withJSONObject: request)) ?? Data()
    _ = (data + Data([0x0A])).withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    var response = Data()
    var buf = [UInt8](repeating: 0, count: 65536)
    let deadline = Date().addingTimeInterval(timeout)
    while true {
        let left = deadline.timeIntervalSinceNow
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ready = left > 0 ? poll(&p, 1, Int32(min(left, 3600) * 1000)) : 0
        if ready == 0 {
            close(fd)
            if optional { return nil }
            fail("\(Brand.name) has not answered in \(Int(timeout)) s (busy on a loaded Mac, or stuck). Try again; if it stays silent, `\(Brand.cli) relaunch` saves the windows and restarts it; what it was doing is in \(Paths.home.appendingPathComponent("hangs.log").path). \(Brand.env)_TIMEOUT=SECONDS waits longer.")
        }
        if ready < 0 { if errno == EINTR { continue } else { break } }
        let n = read(fd, &buf, buf.count)
        if n <= 0 { break }
        response.append(buf, count: n)
    }
    close(fd)
    return try? JSONSerialization.jsonObject(with: response) as? [String: Any]
}

/// How long a command may take: two minutes, or its own `--timeout` and a minute more; commands
/// that wait on purpose (for the user, a download, a page) longer. TOQUE_TIMEOUT overrides.
func replyTimeout(_ name: String, _ a: Args) -> Double {
    if let e = ProcessInfo.processInfo.environment["\(Brand.env)_TIMEOUT"], let t = Double(e), t > 0 { return t }
    if let t = Double(a.options["timeout"] ?? "") { return t + 60 }
    if name == "wait", let t = Double(a[0] ?? "") { return t + 60 }
    if name == "tabs", a.flags.contains("summary") { return 900 }
    return ["signin", "pin", "download", "downloads", "dialog", "wait", "relaunch", "upload"].contains(name) ? 900 : 120
}

/// A scratch instance: TOQUE_HOME is set, so this `toque` talks to a separate app with its own
/// data (and its own cookie jar), never the user's.
let scratch = !(ProcessInfo.processInfo.environment["\(Brand.env)_HOME"] ?? "").isEmpty

/// The app a scratch `toque` starts: TOQUE_APP, else the app this binary is in, else the build beside it.
var scratchApp: String {
    if let a = ProcessInfo.processInfo.environment["\(Brand.env)_APP"], !a.isEmpty { return a }
    let exe = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
    let bin = exe.resolvingSymlinksInPath().deletingLastPathComponent()
    if bin.path.hasSuffix(".app/Contents/Helpers") { return bin.deletingLastPathComponent().deletingLastPathComponent().path }   // a downloaded copy
    return bin.deletingLastPathComponent().appendingPathComponent("build-mac.noindex/\(Brand.name).app").path
}

/// Starts the app: in the background (no window, not in front) unless `front`; a scratch instance
/// as a new copy of the build, with the TOQUE_ variables passed on.
@discardableResult
func launchApp(bundle: String? = nil, extra: [String] = ["--background"], front: Bool = false, hidden: Bool = true) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    var args = (front ? [] : ["-g"]) + (hidden ? ["-j"] : [])
    if scratch {
        args += ["-n", "-a", bundle ?? scratchApp]
        for (k, v) in ProcessInfo.processInfo.environment where k.hasPrefix("\(Brand.env)_") { args += ["--env", "\(k)=\(v)"] }
    } else if let bundle {
        args += ["-a", bundle]
    } else {
        args += ["-b", Brand.bundleID]
    }
    p.arguments = args + ["--args"] + extra
    do { try p.run() } catch { return -1 }
    p.waitUntilExit()
    return p.terminationStatus
}

/// Whether a copy of the app at `bundle` is running (starting up, perhaps, before its socket answers).
func running(_ bundle: String, besides others: Set<Int32> = []) -> Bool {
    let path = URL(fileURLWithPath: bundle).standardized.path
    return NSRunningApplication.runningApplications(withBundleIdentifier: Brand.bundleID)
        .contains { !$0.isTerminated && !others.contains($0.processIdentifier) && $0.bundleURL.map { $0.standardized.path == path } == true }
}

/// Waits for the control socket to answer (true) or for the time to run out.
func waitForApp(seconds: Double = 15) -> Int32? {
    var fd = connect()
    let deadline = Date().addingTimeInterval(seconds)
    while fd == nil && Date() < deadline {
        usleep(20_000)
        fd = connect()
    }
    return fd
}

/// Brings the running app in front of the app the user is using. macOS no longer lets an app put
/// itself in front; a request from outside it, as `open` makes, is honoured. The app has already
/// put the window first among its own.
func bringForward() {
    guard !scratch else { return }   // the scratch app shares the user's bundle id
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: Brand.bundleID).first,
          let url = app.bundleURL else { return }
    let c = NSWorkspace.OpenConfiguration()
    c.activates = true
    let done = DispatchSemaphore(value: 0)
    NSWorkspace.shared.openApplication(at: url, configuration: c) { _, _ in done.signal() }
    _ = done.wait(timeout: .now() + 5)
}

func output(_ reply: Reply, json: Bool, out: String? = nil) {
    emit(json ? JSON.string(reply.json) : reply.text, out: out)
}

/// Prints a reply, or with `--out PATH` writes it to that file and says where and how much, so a
/// big page (`text`, `source`, `snapshot`) need not pass through the caller (hopper#473).
func emit(_ text: String, out: String?) {
    guard let out else { print(text); return }
    let path = (out as NSString).expandingTildeInPath
    let url = URL(fileURLWithPath: path.hasPrefix("/") ? path : FileManager.default.currentDirectoryPath + "/" + path)
    let data = Data((text.hasSuffix("\n") ? text : text + "\n").utf8)
    do { try data.write(to: url) } catch { fail("could not write \(url.path): \(error.localizedDescription)") }
    let lines = text.isEmpty ? 0 : text.split(separator: "\n", omittingEmptySubsequences: false).count
    print("Wrote \(data.count) bytes (\(lines) lines) to \(url.path).")
}

#if BOLT_ONS
BoltOns.install()
#endif
LoginStore.useKeychain()

var argv = Array(CommandLine.arguments.dropFirst())
if argv.isEmpty || ["-h", "--help"].contains(argv[0]) { argv = ["help"] }
// `toque COMMAND -h` prints that command's usage and never runs it (`relaunch -h` quit the app).
if argv[0] != "help", argv.contains(where: { ["-h", "--help"].contains($0) }), let (_, rest) = Catalogue.match(argv) {
    argv = ["help"] + argv.prefix(argv.count - rest.count)
}
// Words agents reach for that name a command: `goto URL` is `open URL` in the target tab.
if argv[0] == "goto" { argv[0] = "open" }

// A site adapter (`toque teams channel …`): built-in commands win; the adapter's own command
// runs in this process's place, with every argument as given.
if Catalogue.match(argv) == nil, let ad = Adapters.find(argv[0]) {
    setenv("\(Brand.env)_ADAPTER", ad.name, 1)
    setenv("\(Brand.env)_ADAPTER_DIR", ad.folder, 1)
    setenv("\(Brand.env)_ADAPTER_DATA", Adapters.dataDir(ad.name).path, 1)
    let cargs = ([ad.run] + argv.dropFirst()).map { strdup($0) } + [nil]
    execv(ad.run, cargs)
    fail("could not run the \(ad.name) adapter (\(ad.run)): \(String(cString: strerror(errno)))")
}

// `toque ui commands` style paths are matched by the catalogue; anything else is unknown.
guard let (info, rest) = Catalogue.match(argv) else {
    fail("unknown command \(argv.prefix(2).joined(separator: " ")); `\(Brand.cli) help`")
}
var args = Args(rest)
// A site adapter reads the page itself: no report of what each action changed.
if ["click", "jsclick", "drag", "key", "type", "choose"].contains(info.name), ProcessInfo.processInfo.environment["\(Brand.env)_ADAPTER"] != nil { args.flags.insert("quiet") }

func absolute(_ p: String) -> String {
    let path = (p as NSString).expandingTildeInPath
    return path.hasPrefix("/") ? path : FileManager.default.currentDirectoryPath + "/" + path
}

// Relative paths for files the app writes or reads are made absolute here, where the cwd is known.
let pathArgs: [String: [Int]] = ["shot": [0], "pdf": [0], "state save": [0], "state load": [0]]
for key in ["file", "from", "har"] where info.live {
    if let f = args.options[key] { args.options[key] = absolute(f) }
}
if let idxs = pathArgs[info.name] {
    for i in idxs where i < args.positional.count { args.positional[i] = absolute(args.positional[i]) }
}
if info.name == "upload" {
    args.positional = args.positional.map { p in
        let full = absolute(p)
        return Int(p) == nil && FileManager.default.fileExists(atPath: full) ? full : p
    }
}

// batch: several commands in one call, one a line (from --file or standard input), each run as
// its own `toque` in turn, stopping at the first that fails unless --keep-going (hopper#485).
if info.name == "batch" {
    func words(_ line: String) -> [String] {
        var out: [String] = [], cur = "", quote: Character? = nil, escaped = false, has = false
        for ch in line {
            if escaped { cur.append(ch); escaped = false; continue }
            if ch == "\\" && quote != "'" { escaped = true; has = true; continue }
            if let q = quote { if ch == q { quote = nil } else { cur.append(ch) }; continue }
            if ch == "'" || ch == "\"" { quote = ch; has = true; continue }
            if ch == " " || ch == "\t" { if has { out.append(cur); cur = ""; has = false }; continue }
            cur.append(ch); has = true
        }
        if has { out.append(cur) }
        return out
    }
    let input: String
    if let f = args.options["file"] {
        guard let s = try? String(contentsOfFile: f, encoding: .utf8) else { fail("could not read \(f)") }
        input = s
    } else {
        input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    }
    let me = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath().path
    var results: [[String: Any]] = [], failed = false, labelled = false
    for raw in input.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) where !raw.isEmpty && !raw.hasPrefix("#") {
        var w = words(raw)
        if w.first == Brand.cli { w.removeFirst() }
        guard let first = w.first else { continue }
        if first == "batch" {
            results.append(args.json ? ["command": raw, "ok": false, "error": "batch inside batch"] : ["text": "$ \(raw)\nbatch inside batch"])
            failed = true
            if args.flags.contains("keep-going") { continue } else { break }
        }
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: me)
        p.arguments = w + (args.json && !w.contains("--json") ? ["--json"] : []) + (args.options["tab"].map { t in w.contains("--tab") ? [] : ["--tab", t] } ?? [])
        p.standardOutput = out; p.standardError = err
        do { try p.run() } catch { fail("could not run \(raw): \(error)") }
        let o = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let e = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        let ok = p.terminationStatus == 0
        if e.contains(AgentFiles.label) { labelled = true }
        let text = (ok ? o : e).trimmingCharacters(in: .newlines)
        if args.json {
            let value = ok ? ((try? JSONSerialization.jsonObject(with: Data(o.utf8), options: [.fragmentsAllowed])) ?? text) : text
            results.append(["command": raw, "ok": ok, ok ? "result" : "error": value])
        } else {
            results.append(["text": "$ \(raw)\n" + text])
        }
        if !ok { failed = true; if !args.flags.contains("keep-going") { break } }
    }
    if labelled { FileHandle.standardError.write(Data((AgentFiles.label + "\n").utf8)) }
    emit(args.json ? JSON.string(results) : results.compactMap { $0["text"] as? String }.joined(separator: "\n\n"), out: args.options["out"])
    exit(failed ? 1 : 0)
}

// Drawing needs AppKit, which BrowserCore leaves out, so the CLI does it here.
if info.name == "hat draw" {
    guard let id = args[0], let out = args[1] else { fail("hat draw NAME FILE.png|DIR.iconset") }
    guard HatList.all.contains(where: { $0.id == id }) else { fail("no hat \(id); `\(Brand.cli) hats` lists them") }
    let url = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
    do {
        if url.pathExtension == "iconset" { try HatArt.writeIconset(id, to: url) }
        else { try HatArt.png(id, pixels: Int(args.options["size"] ?? "") ?? 512, full: args.flags.contains("full")).write(to: url) }
    } catch { fail("could not write \(url.path): \(error)") }
    print(url.path)
    exit(0)
}

if !info.live {
    var failed = false
    do {
        if AgentStop.on, info.name != "help" { throw AgentStop.error }
        var opened: Store?
        func store() throws -> Store { if let s = opened { return s }; let s = try Store(); opened = s; return s }
        let reply = try CoreCommands.run(info.name, args, store: try store())
        output(reply, json: args.json, out: args.options["out"])
        failed = (reply.json as? [String: Any])?["ok"] as? Bool == false
        if info.writes, CoreCommands.isWrite(info.name, args) { ActionLog.add(info.name, args) }
        // Tell a running app what changed (never start it for this).
        let topics = CoreCommands.topics(info.name)
        // The work is done and printed, so a busy app is no failure.
        if info.writes, CoreCommands.isWrite(info.name, args), !topics.isEmpty, let fd = connect() {
            _ = send(["cmd": "changed", "topics": topics], to: fd, timeout: 5, optional: true)
        }
    } catch {
        fail("\(error)")
    }
    exit(failed ? 1 : 0)
}

if AgentStop.on { fail("\(AgentStop.error)") }   // before anything starts, quits or replaces the app
var fd = connect()
if fd == nil {
    if info.name == "quit" || info.name == "relaunch" { print("Not running."); exit(0) }
    if scratch && !FileManager.default.fileExists(atPath: scratchApp) { fail("no app at \(scratchApp) for the scratch instance (TOQUE_APP)") }
    // A start LaunchServices refuses (-600, procNotFound: seen from subagents and just after a quit,
    // hopper#343) is tried twice more; a copy that is running but not yet answering is waited for.
    // (the user's app is any running copy but a build's scratch instance.)
    func up() -> Bool {
        scratch ? running(scratchApp) : NSRunningApplication.runningApplications(withBundleIdentifier: Brand.bundleID)
            .contains { !$0.isTerminated && !($0.bundleURL?.path.contains(".noindex/") ?? false) }
    }
    // One command starts it; others sent at the same moment wait here and find it running (hopper#2601). The lock goes with the process.
    try? FileManager.default.createDirectory(at: Paths.home, withIntermediateDirectories: true)
    let lock = open(Paths.home.appendingPathComponent("starting.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    if lock >= 0 { flock(lock, LOCK_EX); fd = connect() }
    defer { if lock >= 0 { close(lock) } }
    for attempt in 1...3 where fd == nil {
        if attempt > 1 { usleep(1_500_000) }
        let starting = attempt > 1 && up()
        if !starting { launchApp() }
        fd = waitForApp(seconds: starting ? 30 : 15)
    }
}
guard let conn = fd else {
    if lastConnectError == ECONNREFUSED, FileManager.default.fileExists(atPath: Paths.socket) {
        fail("\(Brand.name)'s control socket is there but refuses connections: the app is running without answering. Quit it (osascript -e 'quit app \"\(Brand.name)\"') and try again")
    }
    fail("\(Brand.name) is not running and did not start")
}

/// Whether a process is still there.
func alive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

// relaunch: the app saves everything and quits; this waits, copies a new build in if asked,
// starts it the way the old one was (in the background unless the user was using it), and reports.
if info.name == "relaunch" {
    // The new build is copied while the app still runs, so that only a rename is left once it has quit:
    // any other `toque` command in between would start the old build again (hopper#2474).
    var staged: String?
    if let from = args.options["from"] {
        guard from.hasSuffix(".app"), FileManager.default.fileExists(atPath: from) else { fail("--from takes a built .app") }
        let copy = from + ".new"
        try? FileManager.default.removeItem(atPath: copy)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = [from, copy]
        try? ditto.run(); ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { fail("could not copy \(from); nothing was relaunched") }
        staged = copy
    }
    var request = args.dictionary
    request["cmd"] = info.name
    let sent = send(request, to: conn, timeout: 300)
    if let sent, sent["ok"] as? Bool != true, let e = sent["error"] as? String { staged.map { try? FileManager.default.removeItem(atPath: $0) }; fail(e) }
    guard let reply = sent, reply["ok"] as? Bool == true, let j = reply["json"] as? [String: Any],
          let pid = (j["pid"] as? NSNumber)?.int32Value, let bundle = j["bundle"] as? String else {
        fail("the app did not get ready to relaunch")
    }
    print(reply["text"] as? String ?? "")
    for _ in 0..<1500 where alive(pid) { usleep(10_000) }
    if alive(pid) { fail("the app did not quit; nothing was relaunched (its windows are saved in relaunch.json)") }
    if let staged, let from = args.options["from"] {
        if URL(fileURLWithPath: from).standardized.path == URL(fileURLWithPath: bundle).standardized.path {
            try? FileManager.default.removeItem(atPath: staged)
        } else {
            guard bundle.hasSuffix(".app") else { fail("not running from an app: \(bundle)") }
            try? FileManager.default.removeItem(atPath: bundle)
            do { try FileManager.default.moveItem(atPath: staged, toPath: bundle) } catch { fail("could not put the new build in place: \(error)") }
            print("Copied \(from) to \(bundle).")
        }
    }
    let background = j["background"] as? Bool ?? false
    // The start can fail while macOS still counts the old run (LaunchServices -600, hopper#2084), and
    // the first start of a freshly copied build can take more than half a minute (hopper#2283): try
    // up to three times, and wait on a copy that is running but not yet answering.
    // Other copies of the same bundle (scratch instances with another home) are not the new run.
    let others = Set(NSRunningApplication.runningApplications(withBundleIdentifier: Brand.bundleID).map(\.processIdentifier))
    var fd2: Int32?
    var waited = 0
    for attempt in 1...3 where fd2 == nil {
        if attempt > 1 { usleep(2_000_000) }
        if !running(bundle, besides: others) { launchApp(bundle: bundle, extra: ["--relaunch"], front: j["active"] as? Bool ?? false, hidden: background) }
        fd2 = waitForApp(seconds: 30)
        while fd2 == nil, running(bundle, besides: others), waited < 120 { fd2 = waitForApp(seconds: 10); waited += 10 }
    }
    guard let fd2 else {
        fail("the new run did not start. Its windows are saved in relaunch.json; to bring them back: open -g -a \"\(bundle)\" --args --relaunch")
    }
    guard let done = send(["cmd": "relaunched", "args": [], "options": [:], "flags": []], to: fd2) else { fail("no reply from the new run") }
    if args.json { print(JSON.string(done["json"] ?? NSNull())) } else { print(done["text"] as? String ?? "") }
    exit(0)
}
// The calling Claude session, so each tab can say which conversation opened it.
if args.options["session"] == nil, let s = ProcessInfo.processInfo.environment["CLAUDE_CODE_SESSION_ID"], !s.isEmpty {
    args.options["session"] = s
}
// A tab pinned for this process (Hopper #8): agents running side by side in one Claude session
// share the session's target tab, so a script or subagent pins its own with TOQUE_TAB, as if it
// passed --tab to every command that acts in the target. Not for commands where --tab means
// something else (new: beside it; tab: choose it; tabs and close: lists and closing).
if args.options["tab"] == nil, !["new", "tab", "tabs", "close"].contains(info.name),
   let t = ProcessInfo.processInfo.environment["TOQUE_TAB"], !t.isEmpty {
    args.options["tab"] = t
}
var request = args.dictionary
request["cmd"] = info.name
guard let reply = send(request, to: conn, timeout: replyTimeout(info.name, args)) else { fail("no reply from \(Brand.name)") }
if reply["ok"] as? Bool == true {
    // Standard error, so a script reading the output is not disturbed; an adapter reads for itself.
    if ProcessInfo.processInfo.environment["\(Brand.env)_ADAPTER"] == nil,
       AgentFiles.labels(info.name, args, text: reply["text"] as? String ?? "") {
        FileHandle.standardError.write(Data((AgentFiles.label + "\n").utf8))
    }
    emit(args.json ? JSON.string(reply["json"] ?? NSNull()) : reply["text"] as? String ?? "", out: args.options["out"])
    if info.name == "show" || args.flags.contains("show") { bringForward() }
    // Return only once the app has gone, so the next command starts a fresh one instead of
    // reaching the one that is shutting down.
    if info.name == "quit" || (info.name == "ui run" && args[0] == "app.quit") {
        if scratch {
            // The user's own copy shares the bundle id: wait for the socket to stop answering instead.
            for _ in 0..<50 { guard let c = connect() else { break }; close(c); usleep(100_000) }
        } else {
            for _ in 0..<50 where !NSRunningApplication.runningApplications(withBundleIdentifier: Brand.bundleID).isEmpty { usleep(100_000) }
        }
    }
} else {
    fail(reply["error"] as? String ?? "failed")
}
