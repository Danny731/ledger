// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "LedgerCore",
    platforms: [.iOS(.v27), .macOS(.v27)],
    products: [
        .library(name: "LedgerCore", targets: ["LedgerCore"]),
        .library(name: "LedgerStore", targets: ["LedgerStore"]),
    ],
    targets: [
        .target(name: "LedgerCore"),
        .target(name: "LedgerStore", dependencies: ["LedgerCore"]),
        .executableTarget(name: "xiaoqing-check", dependencies: ["LedgerCore"]),
        .executableTarget(name: "import-verify", dependencies: ["LedgerCore", "LedgerStore"]),
        .executableTarget(name: "backup-verify", dependencies: ["LedgerCore", "LedgerStore"]),
        .testTarget(name: "LedgerCoreTests", dependencies: ["LedgerCore"]),
        .testTarget(name: "LedgerStoreTests", dependencies: ["LedgerStore"]),
    ]
)
