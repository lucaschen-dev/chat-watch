// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "WristAskCore",
    platforms: [.iOS(.v17), .watchOS(.v10), .macOS(.v14)],
    products: [
        .library(name: "WristAskCore", targets: ["WristAskCore"]),
    ],
    targets: [
        .target(name: "WristAskCore"),
        .testTarget(name: "WristAskCoreTests", dependencies: ["WristAskCore"]),
    ]
)
