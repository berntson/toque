import AppKit
import BrowserCore
import IOKit.pwr_mgt
import WebKit

// Keeps the screen on while the user watches a video (SPEC, "The screen stays on for video";
// hopper#951). WebKit holds a display-sleep assertion only for a video that carries its own sound.
// Streaming players often play the picture muted and the sound through another element or Web
// Audio, and WebKit then holds only system sleep, so the screen dims mid-game. Toque holds its own
// assertion while a tab the user can see plays sound and has a video playing.

@MainActor
final class DisplayAwake {
    static let shared = DisplayAwake()

    private var assertion: IOPMAssertionID = 0
    private var held: Bool { assertion != 0 }
    private var timer: Timer?
    private var checking = false

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            MainActor.assumeIsolated { self.check() }
        }
    }

    /// Tabs the user can see that are playing sound: their own windows, on screen, not muted.
    private func audible() -> [Tab] {
        Browser.shared.tabs.values.filter { t in
            t.owner == Person.id && !t.ghost && t.window.isShown && !t.window.isMiniaturized
                && t.window.occlusionState.contains(.visible) && t.playingAudio && !t.userMuted
        }
    }

    /// A video in the frame that is playing and big enough to be watched (not a thumbnail loop).
    private static let probe = """
        return [...document.querySelectorAll('video')].some((v) =>
          !v.paused && !v.ended && v.readyState >= 2 && v.clientWidth >= 200 && v.clientHeight >= 120);
        """

    private func check() {
        guard !checking else { return }
        let tabs = audible()
        guard !tabs.isEmpty else { set(false); return }
        checking = true
        Task {
            defer { checking = false }
            for t in tabs where await watching(t) { set(true); return }
            set(false)
        }
    }

    private func watching(_ t: Tab) async -> Bool {
        if t.dialog != nil { return held }   // a waiting alert runs no script; keep what we had
        let frames = (try? await Drive.frames(t).map { $0.info as WKFrameInfo? }) ?? [nil]
        for f in frames {
            let r = try? await t.webView.callAsyncJavaScript(Self.probe, arguments: [:], in: f, contentWorld: .defaultClient)
            if (r as? Bool) == true { return true }
        }
        return false
    }

    private func set(_ on: Bool) {
        if on, !held {
            var id: IOPMAssertionID = 0
            if IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString,
                                           IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                           "Toque: a video is playing" as CFString, &id) == kIOReturnSuccess {
                assertion = id
            }
        } else if !on, held {
            IOPMAssertionRelease(assertion)
            assertion = 0
        }
    }
}
