// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacroMaestro",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "MacroMaestro", path: "Sources/MacroMaestro")
    ]
)
