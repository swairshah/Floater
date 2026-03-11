// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FloatingChat",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "FloatingChat",
            path: "Sources",
            resources: [
                .process("Resources")
            ]
        )
    ]
)
