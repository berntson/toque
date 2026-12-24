import BrowserCore
import Foundation
import WebKit

// The network log (`toque network`): every request a tab makes, through WebKit's private
// resource-load delegate (`_setResourceLoadDelegate:`, the one Safari's Web Inspector timeline
// sits beside). Only with the `developer.network` setting, and only where WebKit has the call;
// otherwise `network` says it is not available. Requests are kept per tab, the last 2,000. A tab
// Claude drives counts its requests either way (`count`), keeping nothing about them.

@MainActor
final class NetLog: NSObject {
    var entries: [[String: Any]] = []
    var inflight: Set<UInt64> = []
    private var index: [UInt64: Int] = [:]
    /// Requests under way that can change the page: its scripts, styles and fetches, by site.
    private var waiting: [UInt64: String] = [:]
    /// The order requests began in, and where the newest page's own request falls in it: WebKit
    /// never says how a request cut off by leaving a page ended.
    private var order: [UInt64: Int] = [:]
    private var begun = 0, newest = 0

    /// The tab's new page has arrived: what the one before was still asking for is over.
    static func arrived(_ t: Tab) {
        let s = Drive.st(t)
        guard let log = s.net ?? s.counter else { return }
        let old = log.order.filter { $0.value < log.newest }.map(\.key)
        for rid in old { log.order[rid] = nil; log.waiting[rid] = nil; log.inflight.remove(rid) }
    }
    /// Counts requests under way and keeps nothing about them (`count`).
    private var countOnly = false

    /// Counts a tab's requests, for knowing when a page Claude drives has settled. No log: nothing
    /// is kept of a request but its number and site, until it ends.
    static func count(_ t: Tab) {
        let s = Drive.st(t), sel = NSSelectorFromString("_setResourceLoadDelegate:")
        guard s.net == nil, s.counter == nil, t.webView.responds(to: sel) else { return }
        let c = NetLog()
        c.countOnly = true
        t.webView.perform(sel, with: c)
        s.counter = c
    }

    /// Requests to the page's own site still under way (an ad's or tracker's do not hold Claude up).
    static func pending(_ t: Tab) -> Set<UInt64> {
        let s = Drive.st(t)
        guard let log = s.net ?? s.counter, let host = t.webView.url?.host() else { return [] }
        let site = Store.siteHost(host)
        return Set(log.waiting.filter { $0.value == site || $0.value.hasSuffix("." + site) }.keys)
    }

    /// Starts the log for a tab (once); nil when WebKit lacks the delegate.
    @discardableResult
    static func attach(_ t: Tab) -> NetLog? {
        let s = Drive.st(t)
        if let n = s.net { return n }
        let sel = NSSelectorFromString("_setResourceLoadDelegate:")
        guard t.webView.responds(to: sel) else { return nil }
        let log = NetLog()
        t.webView.perform(sel, with: log)   // WebKit holds it weakly; TabState keeps it
        s.net = log
        return log
    }

    /// `_WKResourceLoadInfo.resourceType`, as observed on 18 October 2026 (image, fetch, font,
    /// script, stylesheet, xhr, beacon and document checked; the rest by WebKit's order).
    static let types = ["manifest", "beacon", "csp-report", "document", "image", "fetch", "font", "media", "object", "ping",
                        "script", "stylesheet", "xhr", "xslt"]

    func clear() { entries = []; index = [:]; inflight = []; waiting = [:]; order = [:] }

    private func id(_ info: NSObject) -> UInt64 { (info.value(forKey: "resourceLoadID") as? NSNumber)?.uint64Value ?? 0 }

    private func start(_ info: NSObject, _ request: URLRequest) {
        let rid = id(info)
        let type = (info.value(forKey: "resourceType") as? NSNumber)?.intValue ?? -1
        begun += 1
        order[rid] = begun
        if type == 3, info.value(forKey: "parentFrame") == nil { newest = begun }
        if NetLog.types.indices.contains(type), ["fetch", "xhr", "script", "stylesheet"].contains(NetLog.types[type]), let h = request.url?.host() {
            waiting[rid] = Store.siteHost(h)
        }
        if countOnly { return }
        var d: [String: Any] = ["id": rid, "method": request.httpMethod ?? "GET", "url": request.url?.absoluteString ?? "",
                                "type": type >= 0 && type < NetLog.types.count ? NetLog.types[type] : "other", "start": now()]
        if (info.value(forKey: "loadedFromCache") as? Bool) == true { d["cache"] = true }
        if let h = request.allHTTPHeaderFields, !h.isEmpty { d["requestHeaders"] = h }
        if info.value(forKey: "parentFrame") != nil { d["subframe"] = true }
        index[rid] = entries.count
        entries.append(d)
        inflight.insert(rid)
        if entries.count > 2000 {
            entries.removeFirst(entries.count - 2000)
            index = Dictionary(entries.enumerated().compactMap { i, e in (e["id"] as? UInt64).map { ($0, i) } }) { _, last in last }   // an id can repeat (a load sent twice, or 0 when WebKit gives none): keep the latest, never trap
        }
    }

    private func update(_ info: NSObject, _ f: (inout [String: Any]) -> Void) {
        guard let i = index[id(info)], i < entries.count else { return }
        f(&entries[i])
    }

    private func record(_ response: URLResponse?, into d: inout [String: Any]) {
        guard let r = response else { return }
        if let h = r as? HTTPURLResponse {
            d["status"] = h.statusCode
            d["responseHeaders"] = Dictionary(h.allHeaderFields.map { ("\($0.key)", "\($0.value)") }) { a, _ in a }
        }
        if let m = r.mimeType { d["mime"] = m }
        if r.expectedContentLength >= 0 { d["bytes"] = r.expectedContentLength }
    }

    @objc(webView:resourceLoad:didSendRequest:)
    func didSend(_ webView: WKWebView, resourceLoad: NSObject, request: URLRequest) { start(resourceLoad, request) }

    @objc(webView:resourceLoad:didPerformHTTPRedirection:newRequest:)
    func redirected(_ webView: WKWebView, resourceLoad: NSObject, response: URLResponse, newRequest: URLRequest) {
        update(resourceLoad) { d in
            var hops = d["redirects"] as? [String] ?? []
            hops.append(d["url"] as? String ?? "")
            d["redirects"] = hops
            d["url"] = newRequest.url?.absoluteString ?? ""
        }
    }

    @objc(webView:resourceLoad:didReceiveResponse:)
    func received(_ webView: WKWebView, resourceLoad: NSObject, response: URLResponse) {
        update(resourceLoad) { record(response, into: &$0) }
    }

    @objc(webView:resourceLoad:didCompleteWithError:response:)
    func completed(_ webView: WKWebView, resourceLoad: NSObject, error: Error?, response: URLResponse?) {
        update(resourceLoad) { d in
            record(response, into: &d)
            if let s = d["start"] as? Double { d["ms"] = Int((now() - s) * 1000) }
            if let e = error as NSError? { d["error"] = e.localizedDescription }
        }
        inflight.remove(id(resourceLoad))
        waiting[id(resourceLoad)] = nil
        order[id(resourceLoad)] = nil
    }

    /// The log as HAR 1.2 (what browsers' developer tools export), without bodies, which this
    /// delegate never sees. Cookie and authorization values are left out unless `values`.
    static func har(_ rows: [[String: Any]], page: String, values: Bool) -> [String: Any] {
        let secret: Set<String> = ["cookie", "set-cookie", "authorization", "proxy-authorization"]
        func headers(_ any: Any?) -> [[String: String]] {
            ((any as? [String: String]) ?? [:]).sorted { $0.key < $1.key }.map { k, v in
                ["name": k, "value": !values && secret.contains(k.lowercased()) ? "(hidden; --values shows it)" : v]
            }
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let entries: [[String: Any]] = rows.map { d in
            let url = d["url"] as? String ?? ""
            let query = URLComponents(string: url)?.queryItems?.map { ["name": $0.name, "value": $0.value ?? ""] } ?? []
            let resHeaders = headers(d["responseHeaders"])
            let ms = d["ms"] as? Int ?? -1
            return [
                "startedDateTime": iso.string(from: Date(timeIntervalSince1970: d["start"] as? Double ?? 0)),
                "time": max(ms, 0),
                "request": ["method": d["method"] as? String ?? "GET", "url": url, "httpVersion": "", "cookies": [], "headers": headers(d["requestHeaders"]),
                            "queryString": query, "headersSize": -1, "bodySize": -1],
                "response": ["status": d["status"] as? Int ?? 0, "statusText": d["error"] as? String ?? "", "httpVersion": "", "cookies": [], "headers": resHeaders,
                             "content": ["size": (d["bytes"] as? Int64).map(Int.init) ?? -1, "mimeType": d["mime"] as? String ?? ""],
                             "redirectURL": resHeaders.first { $0["name"]?.lowercased() == "location" }?["value"] ?? "", "headersSize": -1, "bodySize": -1],
                "cache": [:], "timings": ["send": 0, "wait": max(ms, 0), "receive": 0],
                "_resourceType": d["type"] as? String ?? "", "_fromCache": d["cache"] as? Bool ?? false,
            ]
        }
        return ["log": ["version": "1.2", "creator": ["name": Brand.name, "version": "1"], "pages": [["id": "page_1", "title": page, "startedDateTime": entries.first?["startedDateTime"] ?? "", "pageTimings": [:]]],
                        "entries": entries]]
    }

    static func line(_ d: [String: Any]) -> String {
        let status = d["error"] != nil ? "ERR" : (d["status"].map { "\($0)" } ?? "…")
        let size = (d["bytes"] as? Int64).map { $0 >= 1024 ? "\($0 / 1024) KB" : "\($0) B" } ?? ""
        let ms = (d["ms"] as? Int).map { "\($0) ms" } ?? ""
        return [status.padding(toLength: 4, withPad: " ", startingAt: 0), (d["method"] as? String ?? "").padding(toLength: 5, withPad: " ", startingAt: 0),
                (d["type"] as? String ?? "").padding(toLength: 10, withPad: " ", startingAt: 0), ms.padding(toLength: 8, withPad: " ", startingAt: 0),
                size.padding(toLength: 8, withPad: " ", startingAt: 0), (d["cache"] as? Bool == true ? "cache " : "") + (d["url"] as? String ?? "")
                + ((d["error"] as? String).map { "  (\($0))" } ?? "")].joined(separator: " ")
    }
}
