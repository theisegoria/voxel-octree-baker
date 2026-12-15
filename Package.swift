// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VoxelOctreeBaker",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [
        .library(name: "StudioKit", targets: ["StudioKit"]),
        .library(name: "SVOReader", targets: ["SVOReader"]),
        .library(name: "CompanionFormat", targets: ["CompanionFormat"]),
        .library(name: "ScanCore", targets: ["ScanCore"]),
        .executable(name: "svo-bake", targets: ["CommandLineTool"])
    ],
    targets: [
        .systemLibrary(name: "CNeuralLight", path: "Sources/CNeuralLight"),
        .target(name: "StudioKit", dependencies: ["CompanionFormat", "CNeuralLight", "SVOReader"], path: "Sources/Kit"),
        .executableTarget(name: "CommandLineTool", dependencies: ["StudioKit"], path: "Sources/CLI"),
        .testTarget(name: "KitTests", dependencies: ["StudioKit", "CompanionFormat"], path: "Tests/KitTests"),
        // The iPhone companions. CompanionFormat holds the capture bundle types and must not import StudioKit.
        // ScanCore is the LiDAR capture layer for iOS; its replay half also builds on macOS so tests can run there.
        .target(name: "CompanionFormat", path: "Sources/CompanionFormat"),
        .target(name: "ScanCore", path: "Sources/ScanCore"),
        .target(name: "ScanFixtures", dependencies: ["ScanCore", "CompanionFormat"], path: "Tests/ScanFixtures"),
        .testTarget(name: "ScanCoreTests", dependencies: ["ScanCore", "ScanFixtures"], path: "Tests/ScanCoreTests"),
        .testTarget(name: "CompanionFormatTests", dependencies: ["CompanionFormat", "ScanCore", "ScanFixtures", "StudioKit"],
                    path: "Tests/CompanionFormatTests"),
        // Shared by the Mac and the iPhone viewer. The bridge wraps Runtime/svo.hpp and Runtime/svo_chunks.hpp unchanged.
        .target(name: "SVORuntimeBridge", path: "Sources/SVOReader/Bridge"),
        .target(name: "SVOReader", dependencies: ["SVORuntimeBridge"], path: "Sources/SVOReader", exclude: ["Bridge"]),
        .testTarget(name: "SVOReaderTests", dependencies: ["SVOReader", "SVORuntimeBridge"], path: "Tests/SVOReaderTests")
    ],
    cxxLanguageStandard: .cxx20
)
