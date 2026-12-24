import AppKit
import BrowserCore

// The lock beside the downloads button: the password manager's state at a glance (closed or open padlock) and a
// menu to unlock, keep logins unlocked for longer, or lock now. The password manager can lock by itself (time,
// sleep, its own command), so the state is read again every 20 seconds and whenever the menu opens.

@MainActor
final class LockMenu: NSObject, NSMenuDelegate {
    static let shared = LockMenu()
    private(set) var status: [String: Any] = ["unlocked": false]
    private var timer: Timer?

    var isUnlocked: Bool { status["unlocked"] as? Bool == true }

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in MainActor.assumeIsolated { LockMenu.shared.refresh() } }
    }

    /// Reads the password manager's state off the main thread, then redraws every window's lock.
    func refresh() {
        Task.detached {
            let s = LoginStore.status()
            await MainActor.run {
                LockMenu.shared.status = s
                for tab in Browser.shared.tabs.values { tab.refreshLockItem() }
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func item(_ title: String, _ action: Selector?, _ value: String? = nil) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.representedObject = value
            i.isEnabled = action != nil
            menu.addItem(i)
        }
        guard LoginStore.provider != nil else { item("No Password Manager", nil); return }
        status = LoginStore.status()
        if isUnlocked {
            item("Unlocked · \(status["remaining"] as? String ?? "") left", nil)
            menu.addItem(.separator())
            for (title, value) in [("30 Minutes", "30m"), ("1 Hour", "1h"), ("3 Hours", "3h"), ("8 Hours", "8h")] {
                item("Keep Unlocked for \(title)", #selector(stay(_:)), value)
            }
            menu.addItem(.separator())
            item("Lock", #selector(lock(_:)))
        } else {
            item("Locked", nil)
            menu.addItem(.separator())
            item("Unlock", #selector(unlock(_:)))
            for (title, value) in [("1 Hour", "1h"), ("3 Hours", "3h")] {
                item("Unlock for \(title)", #selector(unlock(_:)), value)
            }
        }
    }

    @objc func unlock(_ sender: NSMenuItem?) {
        let duration = sender?.representedObject as? String
        Task {
            _ = await Unlock.check(reason: "unlock your logins", duration: duration)
            refresh()
        }
    }

    @objc func stay(_ sender: NSMenuItem) {
        guard let d = sender.representedObject as? String else { return }
        Task.detached {
            _ = LoginStore.stay(d)
            await MainActor.run { LockMenu.shared.refresh() }
        }
    }

    @objc func lock(_ sender: Any?) {
        LoginStore.lock()
        refresh()
    }
}

extension Tab {
    static let lockID = NSToolbarItem.Identifier("lock")

    /// A plain toolbar button, drawn as the others are (glass and all), whose menu opens under it.
    func makeLockItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: Tab.lockID)
        item.label = "Logins"
        item.isBordered = !WindowLook.current.themed
        item.target = self
        item.action = #selector(showLockMenu(_:))
        setLockImage(item)
        return item
    }

    @objc func showLockMenu(_ sender: Any?) {
        guard let content = window.contentView else { return }
        let menu = NSMenu()
        menu.delegate = LockMenu.shared
        LockMenu.shared.menuNeedsUpdate(menu)
        // Under the pointer, at the toolbar's bottom edge, as a toolbar menu opens.
        let mouse = content.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let bottom = content.convert(NSPoint(x: 0, y: window.contentLayoutRect.maxY), from: nil).y
        menu.popUp(positioning: nil, at: NSPoint(x: mouse.x - 12, y: bottom - 2), in: content)
    }

    func refreshLockItem() {
        if let item = items[Tab.lockID] { setLockImage(item) }
    }

    private func setLockImage(_ item: NSToolbarItem) {
        let open = LockMenu.shared.isUnlocked
        item.image = NSImage(systemSymbolName: open ? "lock.open" : "lock", accessibilityDescription: open ? "Logins unlocked" : "Logins locked")
        item.toolTip = open ? "Logins unlocked · \(LockMenu.shared.status["remaining"] as? String ?? "") left" : "Logins locked"
    }
}
