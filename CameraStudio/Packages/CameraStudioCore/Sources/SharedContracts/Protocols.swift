import Foundation

/// 协议只传递 Sendable 值；真实设备对象必须留在平台适配器的隔离域中。
public protocol CameraProvider: Sendable {
    func events() async -> AsyncStream<CameraEvent>
    func connect() async throws
    func disconnect() async
    func download(_ file: CameraFile, to destination: URL) async throws
}

public protocol CameraPhotoImporting: CameraProvider {
    func importLatestPhoto() async throws
}

public protocol CameraCardManaging: CameraPhotoImporting {
    func cardPhotos() async throws -> CameraCardCatalog
    func cardThumbnail(id: String, sessionID: UUID) async throws -> Data?
    func importCardPhotos(_ selection: CameraCardSelection) async throws
    func deleteCardPhotos(_ selection: CameraCardSelection) async throws
}

public protocol AssetRepository: Sendable {
    func session() async throws -> CaptureSession
    func assets() async throws -> [PhotoAsset]
    func importFile(at source: URL, originalName: String?) async throws -> PhotoAsset
    func originalURL(for asset: PhotoAsset) async throws -> URL
}
