import Foundation

struct XauAppRelease {
    let version: String?
    let build: String?

    init(info: [String: Any]? = Bundle.main.infoDictionary) {
        version = Self.number(info?["CFBundleShortVersionString"]).map { "v\($0)" }
        build = Self.number(info?["CFBundleVersion"])
    }

    var summary: String? {
        guard let version, let build else { return nil }
        return "XauXat \(version) (\(build))"
    }

    private static func number(_ value: Any?) -> String? {
        guard let value = value as? String, !value.isEmpty, value.utf8.count <= 32,
              value.split(separator: ".", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } })
        else { return nil }
        return value
    }
}
