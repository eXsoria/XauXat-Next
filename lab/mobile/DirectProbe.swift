// Real C bridge with synthetic, deliberately offline operator entries.
import Foundation

@main
struct DirectProbe {
    static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = Array(folder.path.utf8)
        let routers: [[String: Any]] = ["a", "b"].enumerated().map { index, letter in
            ["onion": String(repeating: letter, count: 56) + ".onion",
             "port": 5223, "pin": Data(repeating: UInt8(index + 1), count: 32).base64EncodedString()]
        }
        let config = Array(try JSONSerialization.data(withJSONObject: ["enabled": true, "routers": routers]))
        let key = [UInt8](repeating: 3, count: 32)
        let scope = [UInt8](repeating: 4, count: 48)
        let handle = xau_v3_new(path, path.count, key, key.count, scope, scope.count, config, config.count)
        precondition(handle > 0)
        let request = Array(#"{"op":"invite"}"#.utf8)
        var out: UInt8 = 0
        precondition(xau_v3_route(handle, 0, 0) == 0)
        precondition(xau_v3_call(handle, request, request.count, &out, 1) == -9)
        precondition(xau_v3_close(handle) == 0)
        precondition(xau_v3_call(handle, request, request.count, &out, 1) == -2)
        let contents = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        precondition(contents.isEmpty)
        print("swift-direct-offline-ok")
    }
}
