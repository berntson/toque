import BrowserCore
import SwiftUI
import WebKit

// Downloads go to the app's folder in Files (On My iPhone › Toque), and are recorded as on the Mac.

@MainActor @Observable
final class Downloads: NSObject, WKDownloadDelegate {
    struct Item: Identifiable { let id: Int; var name: String; var file: URL; var progress: Progress; var state = "active" }
    private(set) var items: [Item] = []
    @ObservationIgnored private var byDownload: [ObjectIdentifier: (download: WKDownload, id: Int)] = [:]
    static let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    var active: Int { items.filter { $0.state == "active" }.count }

    func take(_ d: WKDownload) { d.delegate = self }

    func download(_ d: WKDownload, decideDestinationUsing r: URLResponse, suggestedFilename: String) async -> URL? {
        let safe = suggestedFilename.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let name = safe.isEmpty ? "Download" : safe
        let ext = (name as NSString).pathExtension, stem = (name as NSString).deletingPathExtension
        var file = Self.folder.appendingPathComponent(name), n = 2
        while FileManager.default.fileExists(atPath: file.path) {
            file = Self.folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"); n += 1
        }
        // A private tab's download leaves the file and no record.
        let hidden = Phone.shared.tabs.first { $0.web === d.webView }?.isPrivate ?? false
        let id = (hidden ? nil : try? Phone.shared.store.startDownload(url: r.url?.absoluteString ?? "", actor: Person.id)) ?? -items.count - 1
        byDownload[ObjectIdentifier(d)] = (d, id)
        items.insert(Item(id: id, name: file.lastPathComponent, file: file, progress: d.progress), at: 0)
        Phone.shared.message = "Downloading \(file.lastPathComponent)"
        return file
    }

    func downloadDidFinish(_ d: WKDownload) { end(d, "done") }
    func download(_ d: WKDownload, didFailWithError e: Error, resumeData: Data?) { end(d, "failed") }

    private func end(_ d: WKDownload, _ state: String) {
        guard let (_, id) = byDownload.removeValue(forKey: ObjectIdentifier(d)), let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].state = state
        let size = (try? items[i].file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        try? Phone.shared.store.updateDownload(id: id, path: items[i].file.path, bytes: size, state: state)
        Phone.shared.message = state == "done" ? "Downloaded \(items[i].name)" : "Couldn’t download \(items[i].name)"
    }

    func cancel(_ item: Item) { byDownload.values.first { $0.id == item.id }?.download.cancel() }
}
