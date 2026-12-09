// swift-tools-version: 6.0
import PackageDescription

// 共享业务同时面向 Mac 和 iPad；平台 UI/API 仅存在于适配包和 App 中。
let package = Package(
    name: "CameraStudioCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: ["SharedContracts", "CameraEngine", "CaptureEngine", "AssetEngine", "Infrastructure", "SharedFeatures", "RenderEngine", "ExportEngine", "MetadataEngine"].map {
        .library(name: $0, targets: [$0])
    },
    targets: [
        .target(name: "SharedContracts", resources: [.process("Resources")]),
        .target(name: "CameraEngine", dependencies: ["SharedContracts"]),
        .target(name: "AssetEngine", dependencies: ["SharedContracts"]),
        .target(name: "CaptureEngine", dependencies: ["SharedContracts"]),
        .target(name: "MetadataEngine", dependencies: ["SharedContracts"]),
        .target(name: "Infrastructure", dependencies: ["SharedContracts", "MetadataEngine"]),
        .target(name: "RenderEngine", dependencies: ["SharedContracts", "MetadataEngine"],
                resources: [.copy("MetalLibraries")]),
        .target(name: "ExportEngine", dependencies: ["RenderEngine"]),
        .target(name: "SharedFeatures", dependencies: ["SharedContracts", "CaptureEngine", "RenderEngine", "ExportEngine"],
                resources: [.copy("Resources/UserGuide")]),
        .testTarget(name: "CameraStudioCoreTests", dependencies: ["CameraEngine", "CaptureEngine", "AssetEngine", "Infrastructure", "RenderEngine", "ExportEngine", "SharedFeatures", "MetadataEngine"])
    ]
)
