// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TrafficFloat",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "TrafficFloat", targets: ["TrafficFloat"])],
    targets: [
        .target(name: "TrafficCore"),
        .executableTarget(name: "TrafficFloat", dependencies: ["TrafficCore"]),
        .testTarget(name: "TrafficCoreTests", dependencies: ["TrafficCore"]),
    ]
)
