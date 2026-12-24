import Foundation

// One of Toque's content blockers for Safari. Safari holds each to 150,000 rules, so there are several of
// these, all this same code: the number that ends the bundle identifier says which file it hands over.
// The app writes the files (Blocklists.writeSafari); this only passes one on, in the little memory iOS allows.

final class Blocker: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let n = Bundle.main.bundleIdentifier?.last.map(String.init) ?? "0"
        let group = (Bundle.main.object(forInfoDictionaryKey: "ToqueGroup") as? String).flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
        var file = group?.appendingPathComponent("Library/Caches/Toque/lists/safari/\(n).json")
        if file.map({ !FileManager.default.fileExists(atPath: $0.path) }) ?? true { file = Bundle.main.url(forResource: "nothing", withExtension: "json") }
        let item = NSExtensionItem()
        item.attachments = [NSItemProvider(contentsOf: file!)!]
        context.completeRequest(returningItems: [item])
    }
}
