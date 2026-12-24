import Foundation
import NaturalLanguage

// Finding a bookmark by what it is about ("that site about sleep and memory"), not only by its
// words. Everything runs on the Mac; nothing is sent anywhere.
//
// 1. Each bookmark's title, site, tags, note and summary become a sentence vector (Apple's
//    NaturalLanguage), kept in bookmark_vectors until that text changes.
// 2. Apple's on-device model (LocalModel) guesses what the wanted page would say: a likely title
//    and its key terms ("math can't prove everything about itself" → Gödel, incompleteness). A
//    bookmark scores by the closer of the query and that guess, with a lift for words found as
//    written.
// 3. The model reads the best 30 and picks the ones that fit, best first (`fits`); the rest follow.
//
// Without the model (or with `fast`) only the query's own vector and words count. Measured on
// test/bookmark-search.json with scripts/bookmark-eval.sh (docs/GUIDE.md has the numbers).

extension Store {
    /// The text a bookmark is found by.
    static func meaningText(_ r: [String: Any]) -> String {
        let host = URL(string: r["url"] as? String ?? "")?.host()?.replacingOccurrences(of: "www.", with: "") ?? ""
        let tags = (r["tags"] as? [String] ?? []).map { $0.replacingOccurrences(of: "-", with: " ") }.joined(separator: ", ")
        let parts = [r["title"] as? String ?? "", host, tags, r["note"] as? String ?? "", r["summary"] as? String ?? ""]
        return String(parts.filter { !$0.isEmpty }.joined(separator: ". ").prefix(2000))
    }

    static let rerankCount = 30

    /// Bookmarks closest in meaning to QUERY, best first, each with its `score` (closeness, 0–1)
    /// and, when the model chose, `fits`. `fast` skips the model.
    public func findBookmarks(_ query: String, limit: Int = 10, fast: Bool = false) throws -> [[String: Any]] {
        guard let embedding = NLEmbedding.sentenceEmbedding(for: .english) else {
            throw CoreError("this Mac has no English sentence embedding (NaturalLanguage)")
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let qv = embedding.vector(for: q).map({ $0.map(Float.init) }) else { return [] }
        let useModel = !fast && LocalModel.status.ok

        // What the page would likely say, in its own words.
        let guess = useModel ? (LocalModel.ask(Store.guessInstructions, q) ?? "").replacingOccurrences(of: "*", with: "") : ""
        let gv = guess.isEmpty ? nil : embedding.vector(for: guess).map { $0.map(Float.init) }
        let words = Store.words(q)
        let guessWords = Array(Set(Store.words(guess)).subtracting(words).subtracting(Store.guessLabels))

        var cached: [Int: (String, [Float])] = [:]
        for r in try db.rows("SELECT bookmark_id, digest, vector FROM bookmark_vectors") {
            if let id = r["bookmark_id"] as? Int, let d = r["digest"] as? String, let data = r["vector"] as? Data {
                cached[id] = (d, data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) })
            }
        }
        var scored: [[String: Any]] = []
        var fresh: [(id: Int, digest: String, vector: Data)] = []
        for var r in try bookmarks() {
            guard let id = r["id"] as? Int else { continue }
            let text = Store.meaningText(r)
            let digest = Settings.sha(text)
            var v: [Float]
            if let (d, cv) = cached[id], d == digest { v = cv }
            else {
                v = embedding.vector(for: text)?.map(Float.init) ?? []
                if !v.isEmpty { fresh.append((id, digest, v.withUnsafeBufferPointer { Data(buffer: $0) })) }
            }
            guard v.count == qv.count else { continue }
            let hay = (text + " " + (r["url"] as? String ?? "")).lowercased()
            var score = Store.cosine(qv, v) + 0.2 * Store.found(words, in: hay)
            if let gv, gv.count == v.count {
                score = max(score, Store.cosine(gv, v) + 0.4 * Store.found(guessWords, in: hay))
            }
            r["score"] = (score * 1000).rounded() / 1000
            scored.append(r)
        }
        // Written after the vectors are made, so the app never waits on the database meanwhile. A
        // bookmark removed since is skipped.
        if !fresh.isEmpty {
            try db.transaction {
                for f in fresh {
                    try db.run("INSERT OR REPLACE INTO bookmark_vectors(bookmark_id, digest, vector) SELECT id, ?, ? FROM bookmarks WHERE id=?", [f.digest, f.vector, f.id])
                }
            }
        }
        scored.sort { ($0["score"] as? Double ?? 0) > ($1["score"] as? Double ?? 0) }
        guard useModel, scored.count > 1 else { return Array(scored.prefix(limit)) }

        // The model reads the best candidates and names those that fit.
        let top = Array(scored.prefix(Store.rerankCount))
        let list = top.enumerated().map { "\($0.offset + 1). \(Store.meaningText($0.element).prefix(300))" }.joined(separator: "\n")
        guard let answer = LocalModel.ask(Store.pickInstructions,
            "Description: \(q)\n\nBookmarks:\n\(list)\n\nWhich bookmarks fit the description? Answer with their numbers only, best fit first, separated by commas.")
        else { return Array(scored.prefix(limit)) }
        var seen = Set<Int>()
        let picked = answer.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            .filter { (1...top.count).contains($0) && seen.insert($0).inserted }
        let fits = picked.map { var r = top[$0 - 1]; r["fits"] = true; return r }
        let rest = scored.enumerated().filter { !seen.contains($0.offset + 1) }.map { var r = $0.element; r["fits"] = false; return r }
        return Array((fits + rest).prefix(limit))
    }

    static let guessInstructions = "Someone describes a web page they bookmarked. Write what the page itself most likely says: a likely title, then the key terms, names and topics it would contain. One or two lines, no commentary."
    static let pickInstructions = "You help someone find a page they bookmarked from a loose description of what it was about. Judge by what each page is about, not by shared words."
    /// Labels the model puts in its guess, not words of the page.
    static let guessLabels: Set<String> = ["title", "key", "terms", "names", "topics", "and", "the"]

    static func words(_ s: String) -> [String] {
        s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count > 2 }
    }

    /// The share of WORDS that appear in HAY.
    static func found(_ words: [String], in hay: String) -> Double {
        words.isEmpty ? 0 : Double(words.filter { hay.contains($0) }.count) / Double(words.count)
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in a.indices { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        return na > 0 && nb > 0 ? Double(dot / (na.squareRoot() * nb.squareRoot())) : 0
    }
}

// MARK: Doctor (App Kit DATA rule 5: derived data carries a digest and is rebuilt when it differs)

extension Store {
    /// Whether bookmark_vectors matches the bookmarks: each vector's digest is the digest of its
    /// bookmark's text now and its length is the embedding's, and no vector outlives its bookmark.
    /// Unless `checkOnly`, stale and orphaned vectors are rebuilt or dropped (derived data; a search
    /// would do the same). Bookmarks never searched have no vector yet, which is fine.
    public func checkVectors(checkOnly: Bool) throws -> [String: Any] {
        let embedding = NLEmbedding.sentenceEmbedding(for: .english)
        var stored: [Int: (digest: String, count: Int)] = [:]
        for r in try db.rows("SELECT bookmark_id, digest, length(vector) AS bytes FROM bookmark_vectors") {
            if let id = r["bookmark_id"] as? Int, let d = r["digest"] as? String {
                stored[id] = (d, (r["bytes"] as? Int ?? 0) / MemoryLayout<Float>.size)
            }
        }
        var current = 0, missing = 0
        var stale: [(id: Int, text: String, digest: String)] = []
        for r in try bookmarks(owners: .all) {
            guard let id = r["id"] as? Int else { continue }
            let text = Store.meaningText(r), digest = Settings.sha(text)
            guard let s = stored.removeValue(forKey: id) else { missing += 1; continue }
            if s.digest == digest && (embedding == nil || s.count == embedding!.dimension) { current += 1 }
            else { stale.append((id, text, digest)) }
        }
        let orphans = stored.keys.sorted()
        var rebuilt = 0
        if !checkOnly, !stale.isEmpty || !orphans.isEmpty {
            try db.transaction {
                for id in orphans { _ = try db.run("DELETE FROM bookmark_vectors WHERE bookmark_id=?", [id]) }
                for s in stale {
                    if let v = embedding?.vector(for: s.text)?.map(Float.init) {
                        let data = v.withUnsafeBufferPointer { Data(buffer: $0) }
                        _ = try db.run("INSERT OR REPLACE INTO bookmark_vectors(bookmark_id, digest, vector) VALUES(?,?,?)", [s.id, s.digest, data])
                        rebuilt += 1
                    } else {
                        _ = try db.run("DELETE FROM bookmark_vectors WHERE bookmark_id=?", [s.id])
                    }
                }
            }
        }
        return ["current": current, "stale": stale.map(\.id), "orphans": orphans, "missing": missing,
                "rebuilt": rebuilt, "removed": checkOnly ? 0 : orphans.count + stale.count - rebuilt,
                "ok": checkOnly ? stale.isEmpty && orphans.isEmpty : true]
    }
}
