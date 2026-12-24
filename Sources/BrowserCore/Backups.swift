import Foundation

// Thinning scheduled backup copies, App Kit's rule (DATA rule 4, `parts/backups/thin-backups`):
// every copy from the last 14 days, then the newest of each week back to 8 weeks, then the newest
// of each month back to 6 months, and always the newest. Only files named PREFIX…YYYYMMDDTHHMMSSZ
// are touched, so copies made before a migration (`browser-before-…`) are never pruned.

public enum Backups {
    public struct Copy { public let url: URL; public let date: Date }

    public static func copies(dir: URL, prefix: String) -> [Copy] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) }.compactMap { name in
            guard let r = name.range(of: #"\d{8}T\d{6}Z"#, options: .regularExpression), let d = f.date(from: String(name[r])) else { return nil }
            return Copy(url: dir.appendingPathComponent(name), date: d)
        }
    }

    /// The copies to keep, by the rule above.
    public static func keep(_ copies: [Copy], now: Date, daily: Int = 14, weekly: Int = 8, monthly: Int = 6) -> Set<URL> {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let newestFirst = copies.sorted { $0.date > $1.date }
        var keep = Set<URL>()
        if let first = newestFirst.first { keep.insert(first.url) }
        var weeks = Set<String>(), months = Set<String>()
        for c in newestFirst {
            let age = now.timeIntervalSince(c.date) / 86400
            if age <= Double(daily) { keep.insert(c.url); continue }
            let w = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: c.date)
            let week = "\(w.yearForWeekOfYear ?? 0)-\(w.weekOfYear ?? 0)"
            if age <= Double(weekly * 7) {
                if weeks.insert(week).inserted { keep.insert(c.url) }
                continue
            }
            let m = cal.dateComponents([.year, .month], from: c.date)
            let month = "\(m.year ?? 0)-\(m.month ?? 0)"
            if age <= Double(monthly) * 31, months.insert(month).inserted { keep.insert(c.url) }
        }
        return keep
    }

    /// Deletes the scheduled copies the rule does not keep.
    public static func thin(dir: URL, prefix: String, now: Date) throws {
        let all = copies(dir: dir, prefix: prefix)
        let kept = keep(all, now: now)
        for c in all where !kept.contains(c.url) { try FileManager.default.removeItem(at: c.url) }
    }
}
