import Foundation

public struct CameraFile: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public enum CameraState: String, Sendable {
    case disconnected, connecting, connected, disconnecting, failed
}

public enum CameraEvent: Sendable {
    case stateChanged(CameraState)
    case catalogReadyChanged(Bool)
    case cardPhotosChanged
    case deviceNameChanged(String?)
    case connectionFailed(String)
    case fileAdded(CameraFile)
}

public struct CaptureSession: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var name: String
    public let createdAt: Date
    public init(id: UUID = UUID(), name: String, createdAt: Date = .now) {
        self.id = id; self.name = name; self.createdAt = createdAt
    }
}

/// 所有持久化路径均相对于项目目录，避免将机器专属绝对路径写入项目。
public struct PhotoAsset: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let sessionID: UUID
    public let originalPath: String
    public let originalName: String
    public let width: Int
    public let height: Int
    public let importedAt: Date
    public var metadata: PhotoMetadata?
    public init(id: UUID, sessionID: UUID, originalPath: String, originalName: String,
                width: Int, height: Int, importedAt: Date = .now, metadata: PhotoMetadata? = nil) {
        self.id = id; self.sessionID = sessionID; self.originalPath = originalPath
        self.originalName = originalName; self.width = width; self.height = height
        self.importedAt = importedAt; self.metadata = metadata
    }
}

public enum TransferState: String, Sendable { case pending, downloading, completed, failed }

public struct TransferTask: Identifiable, Sendable {
    public let id: UUID
    public let file: CameraFile
    public var state: TransferState
    public var error: String?
    public init(file: CameraFile) {
        id = UUID(); self.file = file; state = .pending
    }
}

public enum StudioError: LocalizedError, Sendable {
    case notConnected, unknownFile, invalidImage, invalidProject, unsupportedSchema(Int)
    case jpegEncodingFailed, photoEncodingFailed, originalOverwrite
    case cameraAccessDenied, cameraCatalogReading, noCameraPhoto, cameraDownloadFailed
    case cameraCardUnavailable, cameraCardChanged, cameraPhotoInTransfer, cameraDeleteRestricted, cameraDeleteIncomplete
    case invalidPreset, invalidPresetName, unsupportedPresetVersion
    public var errorDescription: String? {
        switch self {
        case .notConnected: "相机尚未连接"
        case .unknownFile: "相机文件不存在"
        case .cameraAccessDenied: "请在系统设置中允许读取 USB 相机照片"
        case .cameraCatalogReading: "正在读取存储卡目录"
        case .noCameraPhoto: "相机存储卡上没有可导入的照片"
        case .cameraDownloadFailed: "未能从相机接收完整照片"
        case .cameraCardUnavailable: "当前设备无法浏览存储卡"
        case .cameraCardChanged: "相机会话或所选照片已变更，请重新选择"
        case .cameraPhotoInTransfer: "请等待所选照片传输完成后再删除"
        case .cameraDeleteRestricted: "相机或所选照片受到删除保护"
        case .cameraDeleteIncomplete: "相机未能删除全部所选照片"
        case .invalidImage: "无法读取图像，请选择系统支持的 JPEG 或 RAW 图像"
        case .jpegEncodingFailed: "JPEG 编码失败"
        case .photoEncodingFailed: "照片无法按所选格式编码"
        case .originalOverwrite: "导出不能覆盖项目原图或配方，请选择其他位置"
        case .invalidProject: "项目清单或原图路径无效"
        case .unsupportedSchema(let version): "暂不支持项目版本 \(version)"
        case .invalidPreset: "无法读取 CameraStudio 预设文件"
        case .invalidPresetName: "预设名称需为 1 至 80 个字符"
        case .unsupportedPresetVersion: "暂不支持此预设版本"
        }
    }
}
