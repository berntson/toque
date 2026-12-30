// The text of a sealed cookie file (CookieSeal.swift), for scripts/jar-check.sh: unseal KEYFILE FILE,
// or unseal - FILE with the key in hex on standard input.
import CryptoKit
import Foundation
let a = CommandLine.arguments
let raw = a[1] == "-" ? Data((readLine() ?? "").chunks) : try Data(contentsOf: URL(fileURLWithPath: a[1]))
let box = try AES.GCM.SealedBox(combined: Data(contentsOf: URL(fileURLWithPath: a[2])))
FileHandle.standardOutput.write(try AES.GCM.open(box, using: SymmetricKey(data: raw)))
extension String {
    var chunks: [UInt8] { stride(from: 0, to: count - 1, by: 2).compactMap { UInt8(dropFirst($0).prefix(2), radix: 16) } }
}
