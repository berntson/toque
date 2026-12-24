import Foundation

/// A small set of words kept as a JSON file with this Toque's own data. Not in the preferences: every copy
/// running, a test's included, shares those (hopper#2478, hopper#2479).
public struct KeptSet {
    let file: URL, old: () -> [String]

    /// `old`: what an earlier version kept elsewhere, read until the file is first written.
    public init(_ file: URL, old: @autoclosure @escaping () -> [String] = []) { self.file = file; self.old = old }

    public var value: Set<String> {
        get {
            guard let d = try? Data(contentsOf: file) else { return Set(old()) }
            return Set((try? JSONDecoder().decode([String].self, from: d)) ?? [])
        }
        nonmutating set {
            do { try JSONEncoder().encode(newValue.sorted()).write(to: file, options: .atomic) }
            catch { NSLog("Toque: could not write %@: %@", file.lastPathComponent, "\(error)") }
        }
    }
}
