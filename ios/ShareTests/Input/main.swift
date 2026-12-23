// swiftc ios/Share/ShareInput.swift ios/ShareTests/Input/main.swift -o <temporary executable>
import Foundation

func rejects(_ action: () throws -> Void) -> Bool {
    do { try action(); return false } catch { return true }
}

let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: folder) }
let file = folder.appendingPathComponent("item")
let limit = 8 * 1024 * 1024
try Data(repeating: 3, count: limit).write(to: file)
let data = try ShareInput.read(file, limit: limit)
precondition(data.count == limit && data.last == 3)
precondition(rejects { _ = try ShareInput.read(file, limit: limit - 1) })
precondition(rejects { _ = try ShareInput.read(folder, limit: limit) })
precondition(rejects { _ = try ShareInput.read(URL(string: "https://example.invalid")!, limit: limit) })
try Data().write(to: file)
precondition(rejects { _ = try ShareInput.read(file, limit: limit) })
#if canImport(Darwin)
let link = folder.appendingPathComponent("link")
try Data([1]).write(to: file)
try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
precondition(rejects { _ = try ShareInput.read(link, limit: limit) })
#endif
let utf16 = "Olá".data(using: .utf16)!
let text = try ShareInput.text(utf16, utf16: true, limit: 4)
precondition(text == Data("Olá".utf8))
precondition(rejects { _ = try ShareInput.text(utf16, utf16: true, limit: 3) })
precondition(rejects { _ = try ShareInput.fileName("../x", fallback: "item", suffix: "txt") })
let name = try ShareInput.fileName("Fatura", fallback: "item", suffix: "pdf")
precondition(name == "Fatura.pdf")
print("share-input-ok")
