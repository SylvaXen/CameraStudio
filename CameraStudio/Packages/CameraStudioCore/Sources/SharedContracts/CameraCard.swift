import Foundation

public struct CameraCardPhoto: Identifiable, Sendable, Equatable {
    public let file: CameraFile
    public let date: Date?
    public let byteCount: Int64
    public let isProtected: Bool
    public var id: String { file.id }

    public init(file: CameraFile, date: Date?, byteCount: Int64, isProtected: Bool) {
        self.file = file
        self.date = date
        self.byteCount = byteCount
        self.isProtected = isProtected
    }
}

public struct CameraCardCatalog: Sendable {
    public let sessionID: UUID
    public let photos: [CameraCardPhoto]
    public let allowsDeletion: Bool

    public init(sessionID: UUID, photos: [CameraCardPhoto], allowsDeletion: Bool) {
        self.sessionID = sessionID
        self.photos = photos
        self.allowsDeletion = allowsDeletion
    }
}

/// 固定选择的会话和文件。相机重连后，旧选择不得在新会话执行操作。
public struct CameraCardSelection: Sendable {
    public let sessionID: UUID
    public let photoIDs: Set<String>

    public init(sessionID: UUID, photoIDs: Set<String>) {
        self.sessionID = sessionID
        self.photoIDs = photoIDs
    }
}
