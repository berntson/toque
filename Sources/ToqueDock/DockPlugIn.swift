import AppKit
import Hats

// The Dock tile plug-in (Contents/PlugIns/ToqueDock.docktileplugin): the Dock loads it while Toque
// is kept in the Dock, so the chosen hat stays there after the app quits. The running app sets its
// own icon (Look.applyHat) and tells this plug-in when the user picks another hat.

@objc(ToqueDockPlugIn)
public final class ToqueDockPlugIn: NSObject, NSDockTilePlugIn {
    private var tile: NSDockTile?
    private var observer: NSObjectProtocol?

    public func setDockTile(_ dockTile: NSDockTile?) {
        tile = dockTile
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        observer = nil
        guard dockTile != nil else { return }
        observer = DistributedNotificationCenter.default().addObserver(forName: HatArt.changed, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.show(note.object as? String ?? HatArt.saved()) }
        }
        show(HatArt.saved())
    }

    /// Canada is the bundle's own icon; any other hat is drawn over it.
    private func show(_ id: String) {
        guard let tile else { return }
        tile.contentView = id == "canada" ? nil : NSImageView(image: HatArt.image(id))
        tile.display()
    }
}
