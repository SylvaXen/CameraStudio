import Foundation
import UniformTypeIdentifiers

public enum PhotoExportFormat: String, CaseIterable, Identifiable, Sendable {
    case jpeg = "JPEG", png = "PNG", tiff = "TIFF", heic = "HEIC"

    public var id: Self { self }
    public var contentType: UTType {
        switch self {
        case .jpeg: .jpeg
        case .png: .png
        case .tiff: .tiff
        case .heic: .heic
        }
    }
    public var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .png: "png"
        case .tiff: "tiff"
        case .heic: "heic"
        }
    }
    public var supportsQuality: Bool { self == .jpeg || self == .heic }
}

public struct CaptureBannerOptions: Hashable, Sendable {
    public enum Style: String, CaseIterable, Hashable, Sendable { case light, dark, minimal }
    public enum Position: String, CaseIterable, Hashable, Sendable { case top, bottom }
    public var style: Style = .light
    public var position: Position = .bottom
    public var title = ""
    public var showsCamera = true
    public var showsLens = true
    public var showsExposure = true
    public var showsDate = false
    public init() {}
}

public struct PhotoExportOptions: Sendable {
    public var format: PhotoExportFormat = .jpeg
    public var quality = 0.92
    public var metadataPolicy: ExportMetadataPolicy = .preserve
    /// 横幅选项属于可见像素。它和文件内的 EXIF 保留策略独立。
    public var banner: CaptureBannerOptions?
    public init() {}
}
