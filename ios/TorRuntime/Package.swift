// swift-tools-version: 5.9
import PackageDescription

// Keep Tor's copy of OpenSSL out of the Rust engine's link unit.
let package = Package(
    name: "TorRuntime",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [.library(name: "TorRuntime", type: .dynamic, targets: ["TorRuntime"])],
    targets: [
        .binaryTarget(
            name: "tor-nolzma",
            url: "https://github.com/iCepa/Tor.framework/releases/download/409.17.1/tor-nolzma.xcframework.zip",
            checksum: "39579058d205389ce6aaeda6b152b730bed18032ec987487218f9466e9cd6c49"
        ),
        .target(
            name: "TorRuntime",
            dependencies: ["tor-nolzma"],
            linkerSettings: [.linkedLibrary("z")]
        )
    ]
)
