// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "MacClean",
    platforms: [.macOS(.v14)],
    targets: [
        // Always optimised: this is the hot path of every scan
        .target(name: "CScan", path: "Sources/CScan", cSettings: [.unsafeFlags(["-O3"])],
                linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        .executableTarget(name: "MacClean", dependencies: ["CScan"], path: "Sources/MacClean"),
    ]
)
