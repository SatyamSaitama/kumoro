// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Kumoro",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Kumoro",
            path: "Sources/Kumoro"
        ),
        .testTarget(
            name: "KumoroTests",
            dependencies: ["Kumoro"],
            path: "Tests/KumoroTests"
        ),
    ]
)
