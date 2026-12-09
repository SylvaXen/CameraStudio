import CoreImage
import Foundation
import OSLog

enum PhotoKernel: String, CaseIterable {
    case hdrLimit = "studioHDRLimit"
    case sdrTone = "studioSDRTone"
    case detail = "studioDetail"
    case chroma = "studioChroma"
    case fringe = "studioFringe"
    case range = "studioRange"
    case colorRange = "studioRangeColor"
    case sky = "studioSky"
    case heal = "studioHeal"
    case lensHighlights = "studioLensHighlights"
    case polygon = "studioPolygon"
    case ring = "studioRing"

    // 三种运行目标分别加载对应的 Metal 库，文件数据在当前进程中只读取一次。
    private static let library = Result {
        #if os(macOS)
        let sdk = "macosx"
        #elseif targetEnvironment(simulator)
        let sdk = "iphonesimulator"
        #else
        let sdk = "iphoneos"
        #endif
        guard let url = Bundle.module.url(forResource: "PhotoKernels-\(sdk)",
                                          withExtension: "metallib", subdirectory: "MetalLibraries") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    func load() throws -> CIColorKernel {
        try CIColorKernel(functionName: rawValue, fromMetalLibraryData: Self.library.get())
    }

    func loadIfAvailable() -> CIColorKernel? {
        do {
            return try load()
        } catch {
            Logger(subsystem: "CameraStudio.RenderEngine", category: "Metal")
                .error("Cannot load \(self.rawValue, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
