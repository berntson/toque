import Foundation
import PDFKit

// A bookmark's summary written by Toque: the page is fetched (URLSession, no cookies, so only what
// anyone may read), its text pulled out, and Apple's on-device model writes two or three sentences
// saying what it is about. The summary is part of what `bookmarks find` searches.

extension Store {
    /// Two or three sentences about the page at URL (or about TEXT, read from it elsewhere), or an
    /// error saying why not.
    public static func summarize(url: String, title: String, text given: String? = nil) throws -> String {
        let (ok, why) = LocalModel.status
        guard ok else { throw CoreError(why) }
        let text = try given ?? pageText(url)
        guard text.count > 80 else { throw CoreError("too little text on the page to summarize") }
        let prompt = "Title: \(title)\nAddress: \(url)\n\nPage text:\n\(text.prefix(6000))"
        guard var s = LocalModel.ask(summaryInstructions, prompt, transform: true)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !s.isEmpty else { throw CoreError("the on-device model gave no summary (it may have declined the page)") }
        for lead in ["Summary:", "**Summary:**"] where s.hasPrefix(lead) { s = String(s.dropFirst(lead.count)).trimmingCharacters(in: .whitespaces) }
        return s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "\n", with: " ")
    }

    static let summaryInstructions = "You write the summary kept with a bookmark, so its owner can find the page again later by describing it. In two or three short, plain sentences (60 words at most), say what the page covers: its subject, main points and any distinctive names or terms. Start with the subject, not \"This page\". No preamble, lists or markdown."

    /// The readable text of a web page or PDF.
    static func pageText(_ address: String) throws -> String {
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme ?? "") else { throw CoreError("not a web address: \(address)") }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpShouldHandleCookies = false
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        final class Box: @unchecked Sendable { var result: Result<(Data, URLResponse), Error>? }
        let box = Box(), done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { d, r, e in
            box.result = e.map { .failure($0) } ?? .success((d ?? Data(), r ?? URLResponse()))
            done.signal()
        }.resume()
        done.wait()
        let (data, response) = try box.result!.get()
        if let h = response as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            throw CoreError("the page answered \(h.statusCode)" + ([401, 403, 429].contains(h.statusCode) ? "; read it in a tab instead (`toque read | toque bookmarks summarize ID --file -`)" : ""))
        }
        let type = (response.mimeType ?? "").lowercased()
        if type == "application/pdf" || data.starts(with: Array("%PDF".utf8)) {
            guard let pdf = PDFDocument(data: data) else { throw CoreError("could not read the PDF") }
            return (0..<min(pdf.pageCount, 6)).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        guard type.isEmpty || type.contains("html") || type.hasPrefix("text/") else { throw CoreError("not a page with text (\(type))") }
        let html = String(decoding: data, as: UTF8.self)
        return type.contains("html") || html.contains("<html") || html.contains("<body") ? htmlText(html) : html
    }

    /// Plain text from HTML: the description, then the article (or main part, or body) without
    /// scripts, menus, headers and footers.
    static func htmlText(_ html: String) -> String {
        func first(_ pattern: String, in s: String) -> String? {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
                  let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range(at: 1), in: s) else { return nil }
            return String(s[r])
        }
        func strip(_ pattern: String, _ s: String) -> String {
            s.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        let description = first(#"<meta[^>]+(?:name|property)=["'](?:og:)?description["'][^>]+content=["']([^"']*)"#, in: html) ?? ""
        var s = strip(#"<(script|style|noscript|svg|template|iframe)\b.*?</\1\s*>"#, html)
        s = strip(#"<!--.*?-->"#, s)
        s = first(#"<article\b[^>]*>(.*)</article>"#, in: s) ?? first(#"<main\b[^>]*>(.*)</main>"#, in: s) ?? first(#"<body\b[^>]*>(.*)</body>"#, in: s) ?? s
        s = strip(#"<(nav|header|footer|aside|form)\b.*?</\1\s*>"#, s)
        s = strip(#"<[^>]+>"#, s)
        return decodeEntities(description + "\n" + s).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func decodeEntities(_ s: String) -> String {
        var out = s
        for (e, c) in [("&nbsp;", " "), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"),
                       ("&mdash;", "—"), ("&ndash;", "–"), ("&rsquo;", "’"), ("&lsquo;", "‘"), ("&ldquo;", "“"), ("&rdquo;", "”"), ("&hellip;", "…")] {
            out = out.replacingOccurrences(of: e, with: c)
        }
        if let re = try? NSRegularExpression(pattern: #"&#(x?)([0-9a-fA-F]+);"#) {
            for m in re.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed() {
                guard let r = Range(m.range, in: out), let hex = Range(m.range(at: 1), in: out), let num = Range(m.range(at: 2), in: out),
                      let n = UInt32(out[num], radix: out[hex].isEmpty ? 10 : 16), let u = Unicode.Scalar(n) else { continue }
                out.replaceSubrange(r, with: String(Character(u)))
            }
        }
        return out.replacingOccurrences(of: "&amp;", with: "&")
    }
}
