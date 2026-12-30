// swift-tools-version:5.10
import Foundation
import PackageDescription

// BoltOns/ holds this copy's own compiled additions (docs/BOLT-ONS.md). Toque builds without it. Never list a folder here:
// under Documents, macOS stops the build to ask. The other files in BoltOns/ only give a warning.
let boltOns = FileManager.default.fileExists(atPath: Context.packageDirectory + "/BoltOns/BoltOns.swift")
let boltOn: [Target.Dependency] = boltOns ? ["BoltOns"] : []
// Those that show windows or pages, for both apps; apart, so that `toque` doesn't load WebKit for them.
let pageBolts = FileManager.default.fileExists(atPath: Context.packageDirectory + "/BoltOns/pages")
let boltOnFlag: [SwiftSetting] = boltOns ? [.define("BOLT_ONS")] : []

let package = Package(
    name: "Toque",
    platforms: [.macOS("15.0"), .iOS("18.0")],
    products: [
        // The core by itself, for the iPhone app (ios/).
        .library(name: "BrowserCore", targets: ["BrowserCore"]),
        // Keeping devices the same through iCloud: both apps, not `toque`.
        .library(name: "Extras", targets: ["Extras"]),
        .library(name: "CloudSync", targets: ["CloudSync"]),
        .executable(name: "ToqueApp", targets: ["ToqueApp"]),
        .executable(name: "toque", targets: ["toque"]),
        // Wrapped into Contents/PlugIns/ToqueDock.docktileplugin by scripts/build.sh.
        .library(name: "ToqueDock", type: .dynamic, targets: ["ToqueDock"]),
    ],
    targets: [
        // Everything that works with the app closed: storage, settings, the command catalogue.
        .target(name: "BrowserCore",
                path: "Sources/BrowserCore",
                linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(name: "CloudSync", dependencies: ["BrowserCore"], path: "Sources/CloudSync"),
        .target(name: "Extras", dependencies: ["BrowserCore"] + (pageBolts ? ["PageBolts"] : []), path: "Sources/Extras", swiftSettings: pageBolts ? [.define("PAGE_BOLTS")] : []),
        // The Mac app: windows, tabs, WebKit, the live half of the commands.
        .executableTarget(name: "ToqueApp", dependencies: ["BrowserCore", "CloudSync", "Extras", "Hats"] + boltOn, path: "Sources/ToqueApp", swiftSettings: boltOnFlag),
        // The command line: data commands in-process, live commands over the control socket.
        .executableTarget(name: "toque", dependencies: ["BrowserCore", "Hats"] + boltOn, path: "Sources/toque", swiftSettings: boltOnFlag),
        // The app icon's hats (AppKit drawing), shared by the app, `toque hat draw` and the Dock tile plug-in.
        .target(name: "Hats", path: "Sources/Hats"),
        // The Dock tile plug-in: keeps the chosen hat in the Dock while the app is closed.
        .target(name: "ToqueDock", dependencies: ["Hats"], path: "Sources/ToqueDock"),
    ] + (boltOns ? [.target(name: "BoltOns", dependencies: ["BrowserCore"], path: "BoltOns", exclude: pageBolts ? ["pages"] : [])] : [])
      + (pageBolts ? [.target(name: "PageBolts", dependencies: ["BrowserCore"], path: "BoltOns/pages", exclude: ["check.sh", "server.py"])] : [])
)
