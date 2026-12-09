import Foundation
import ImageIO
import MetadataEngine
import SharedContracts

/// 首期使用版本化 JSON 清单作为可迁移索引；后续 SwiftData 可由此重建。
/// Actor 内的文件事务不含 await，避免提交到一半被另一项导入重入。
public actor FileAssetRepository: AssetRepository, PhotoAdjustmentRepository, PhotoStylePresetRepository {
    private struct Manifest: Codable {
        var schemaVersion = 1
        var session: CaptureSession
        var assets: [PhotoAsset] = []
    }
    private let root: URL
    private var manifest: Manifest

    public init(root: URL) throws {
        self.root = root.standardizedFileURL
        let manager = FileManager.default
        for directory in ["Originals", "Temporary/Transfers", "Database"] {
            try manager.createDirectory(at: root.appendingPathComponent(directory), withIntermediateDirectories: true)
        }
        let index = root.appendingPathComponent("Database/project.json")
        if manager.fileExists(atPath: index.path) {
            manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: index))
            guard manifest.schemaVersion == 1 else { throw StudioError.unsupportedSchema(manifest.schemaVersion) }
            guard Set(manifest.assets.map(\.id)).count == manifest.assets.count else { throw StudioError.invalidProject }
            for asset in manifest.assets {
                guard Self.validPath(asset.originalPath),
                      manager.fileExists(atPath: root.appendingPathComponent(asset.originalPath).path)
                else { throw StudioError.invalidProject }
            }
        } else {
            manifest = Manifest(session: CaptureSession(name: "默认拍摄会话"))
            try JSONEncoder().encode(manifest).write(to: index, options: .atomic)
        }
        // 兼容旧项目：optional 字段可直接解码，缺失快照从原图回填，不修改原始图像。
        var upgraded = false
        for index in manifest.assets.indices where manifest.assets[index].metadata == nil {
            if let metadata = try? ImageMetadata.read(at: root.appendingPathComponent(manifest.assets[index].originalPath)) {
                manifest.assets[index].metadata = metadata
                upgraded = true
            }
        }
        if upgraded { try JSONEncoder().encode(manifest).write(to: index, options: .atomic) }
        // 未进入清单的文件不直接删除，保留到恢复目录，便于排查意外中断。
        let known = Set(manifest.assets.map(\.originalPath))
        let originals = try manager.contentsOfDirectory(at: root.appendingPathComponent("Originals"), includingPropertiesForKeys: nil)
        for file in originals where !known.contains("Originals/" + file.lastPathComponent) {
            let recovery = root.appendingPathComponent("Recovery", isDirectory: true)
            try manager.createDirectory(at: recovery, withIntermediateDirectories: true)
            try manager.moveItem(at: file, to: recovery.appendingPathComponent(UUID().uuidString + "-" + file.lastPathComponent))
        }
    }

    public func session() -> CaptureSession { manifest.session }
    public func assets() -> [PhotoAsset] { manifest.assets }

    public func originalURL(for asset: PhotoAsset) throws -> URL {
        guard Self.validPath(asset.originalPath), manifest.assets.contains(where: { $0 == asset }) else {
            throw StudioError.invalidProject
        }
        return root.appendingPathComponent(asset.originalPath)
    }

    public func importFile(at source: URL, originalName: String?) throws -> PhotoAsset {
        let manager = FileManager.default
        let id = UUID()
        let suffix = source.pathExtension.lowercased()
        let relative = "Originals/" + id.uuidString + (suffix.isEmpty ? "" : "." + suffix)
        let staging = root.appendingPathComponent("Temporary/Transfers/" + id.uuidString)
        let destination = root.appendingPathComponent(relative)
        defer { try? manager.removeItem(at: staging) }
        try manager.copyItem(at: source, to: staging)
        // 从实际复制出的文件读取尺寸，拒绝无法解码的输入，原始文件字节保持不变。
        guard let image = CGImageSourceCreateWithURL(staging as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw StudioError.invalidImage }
        let asset = PhotoAsset(id: id, sessionID: manifest.session.id, originalPath: relative,
                               originalName: originalName ?? source.lastPathComponent, width: width, height: height,
                               metadata: try ImageMetadata.read(at: staging))
        try manager.moveItem(at: staging, to: destination)
        var next = manifest
        next.assets.append(asset)
        do {
            try JSONEncoder().encode(next).write(to: root.appendingPathComponent("Database/project.json"), options: .atomic)
            manifest = next
        } catch {
            // 清单写入失败时回滚原图，避免在当前进程中暴露未提交资产。
            try? manager.removeItem(at: destination)
            throw error
        }
        return asset
    }

    public func loadAdjustments(for assetID: UUID) throws -> PhotoAdjustmentRecord {
        let url = adjustmentsURL(for: assetID)
        guard FileManager.default.fileExists(atPath: url.path) else { return PhotoAdjustmentRecord() }
        return try JSONDecoder().decode(PhotoAdjustmentRecord.self, from: Data(contentsOf: url))
    }

    public func saveAdjustments(_ record: PhotoAdjustmentRecord, for assetID: UUID) throws {
        guard manifest.assets.contains(where: { $0.id == assetID }) else { throw StudioError.invalidProject }
        guard record.revision > (try loadAdjustments(for: assetID)).revision else { return }
        let url = adjustmentsURL(for: assetID)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: url, options: .atomic)
    }

    private var presetLibraryURL: URL { root.appendingPathComponent("Database/presets.json") }

    public func photoStylePresets() throws -> [PhotoStylePreset] {
        guard FileManager.default.fileExists(atPath: presetLibraryURL.path) else { return [] }
        let stored = try JSONDecoder().decode([PhotoStylePreset].self, from: Data(contentsOf: presetLibraryURL))
        return try stored.map { try $0.validated() }
    }

    public func savePhotoStylePresets(_ presets: [PhotoStylePreset], replacingExisting: Bool) throws -> [PhotoStylePreset] {
        var existing = try photoStylePresets()
        for preset in try presets.map({ try $0.validated() }) {
            let matchingID = existing.firstIndex { $0.id == preset.id }
            if replacingExisting, let matchingID { existing[matchingID] = preset }
            else if replacingExisting || !existing.contains(where: { $0.withID(preset.id) == preset }) {
                // 导入冲突的文件保留为另一条，重复导入相同内容不会再添加。
                existing.append(matchingID == nil ? preset : preset.withID(UUID()))
            }
        }
        try JSONEncoder().encode(existing).write(to: presetLibraryURL, options: .atomic)
        return existing
    }

    // 新参数使用独立目录，旧版 Recipes 原样保留。
    private func adjustmentsURL(for assetID: UUID) -> URL {
        root.appendingPathComponent("Adjustments").appendingPathComponent(assetID.uuidString + ".json")
    }

    private static func validPath(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return components.count == 2 && components[0] == "Originals" &&
            !components[1].isEmpty && components[1] != "." && components[1] != ".."
    }
}
