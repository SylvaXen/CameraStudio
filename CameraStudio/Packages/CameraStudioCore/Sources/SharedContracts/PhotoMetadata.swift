import Foundation

/// 展示快照仅保存可迁移的字符串；导出始终从原图读取原始类型，避免精度和类型丢失。
public struct MetadataField: Codable, Sendable, Equatable, Identifiable {
    public var id: String { key }
    public let key: String
    public let title: String
    public let value: String
    public init(key: String, title: String, value: String) {
        self.key = key; self.title = title; self.value = value
    }
}
public struct MetadataSection: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public let name: String
    public let fields: [MetadataField]
    public init(name: String, fields: [MetadataField]) { self.name = name; self.fields = fields }
}
public struct PhotoMetadata: Codable, Sendable, Equatable {
    public let sections: [MetadataSection]
    public let orientation: Int?
    public init(sections: [MetadataSection], orientation: Int? = nil) {
        self.sections = sections; self.orientation = orientation
    }
    /// 兼容早期仅有展示快照的项目；新导入保存类型化方向值。
    public var imageOrientation: Int {
        orientation ?? sections.flatMap(\.fields).first { $0.key == "Orientation" }.flatMap { Int($0.value) } ?? 1
    }
}

public enum ExportMetadataPolicy: String, CaseIterable, Identifiable, Sendable {
    case preserve, removeGPS, strip
    public var id: Self { self }
    public var title: String {
        switch self {
        case .preserve: "保留拍摄信息（含 GPS）"
        case .removeGPS: "保留拍摄信息，移除 GPS"
        case .strip: "不保留来源元数据"
        }
    }
}
