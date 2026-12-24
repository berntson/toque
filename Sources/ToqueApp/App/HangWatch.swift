import BrowserCore
import Darwin
import Foundation

// What the app was doing when it stopped answering. Several reports of a Toque silent for minutes
// (hopper#446, #765, #769) left nothing to go on: the hardened runtime keeps `sample` out. So a thread
// of its own asks the main one for a sign of life, and after 15 seconds without one has it write
// where it stands to hangs.log in Toque's folder: function names only, nothing of any page.

private nonisolated(unsafe) var hangFile: Int32 = -1

enum HangWatch {
    private nonisolated(unsafe) static var beat = DispatchTime.now().uptimeNanoseconds   // stands still while the Mac sleeps
    private static let lock = NSLock()
    private static let limit: UInt64 = 15_000_000_000

    /// On the main thread, once.
    @MainActor static func start() {
        var warm = [UnsafeMutableRawPointer?](repeating: nil, count: 4)
        _ = backtrace(&warm, 4)   // its first call loads what it needs, which a signal handler may not
        var act = sigaction()
        act.__sigaction_u.__sa_handler = { _ in
            guard hangFile >= 0 else { return }
            withUnsafeTemporaryAllocation(of: UnsafeMutableRawPointer?.self, capacity: 96) { frames in
                let n = backtrace(frames.baseAddress!, 96)
                backtrace_symbols_fd(frames.baseAddress!, n, hangFile)
            }
        }
        act.sa_flags = SA_RESTART
        sigaction(SIGUSR2, &act, nil)
        let main = pthread_self()
        nonisolated(unsafe) let target = main
        Thread.detachNewThread { watch(target) }
        // For scripts/bugs-check.sh: a scratch instance that stops for a while.
        if Paths.isScratch, let s = ProcessInfo.processInfo.environment["TOQUE_TEST_HANG"].flatMap(UInt32.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { sleep(s) }
        }
    }

    private static func watch(_ main: pthread_t) {
        var told = false
        while true {
            DispatchQueue.main.async { lock.withLock { beat = DispatchTime.now().uptimeNanoseconds } }
            sleep(3)
            let last = lock.withLock { beat }, now = DispatchTime.now().uptimeNanoseconds
            let silent = now > last ? now - last : 0
            if silent < limit { told = false; continue }
            if told { continue }
            told = true
            let path = Paths.home.appendingPathComponent("hangs.log").path
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
            let fd = open(path, O_WRONLY | O_CREAT | O_APPEND | (size > 200_000 ? O_TRUNC : 0), 0o600)
            guard fd >= 0 else { continue }
            let head = Array("\n\(Date().formatted(.iso8601)) no answer for \(silent / 1_000_000_000) s; the main thread is at:\n".utf8)
            _ = write(fd, head, head.count)
            hangFile = fd
            pthread_kill(main, SIGUSR2)
            sleep(1)
            hangFile = -1
            close(fd)
        }
    }
}
