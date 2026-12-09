// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "PlatformAdapters", platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "MacPlatformAdapters", targets: ["MacPlatformAdapters"]),
               .library(name: "iPadPlatformAdapters", targets: ["iPadPlatformAdapters"])],
    targets: [.target(name: "MacPlatformAdapters"), .target(name: "iPadPlatformAdapters")]
)
