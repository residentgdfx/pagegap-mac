// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PageGap",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "PageGap", targets: ["PageGap"])],
    targets: [
        .target(name: "ReaderCore"),
        .executableTarget(name: "PageGap", dependencies: ["ReaderCore"], linkerSettings: [.linkedFramework("Carbon")]),
    ]
)
