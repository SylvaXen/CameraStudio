import Foundation
import SharedContracts
import RenderEngine

public actor ExportService {
    private let renderer: ImageRenderer

    public init(renderer: ImageRenderer) { self.renderer = renderer }

    public func export(source: URL, destination: URL, edits: PhotoAdjustments = .init(), metadataPolicy: ExportMetadataPolicy = .preserve) async throws {
        var options = PhotoExportOptions()
        options.metadataPolicy = metadataPolicy
        try await export(source: source, destination: destination, edits: edits, options: options)
    }

    public func export(source: URL, destination: URL, edits: PhotoAdjustments, options: PhotoExportOptions) async throws {
        guard source.resolvingSymlinksInPath().standardizedFileURL != destination.resolvingSymlinksInPath().standardizedFileURL else {
            throw StudioError.originalOverwrite
        }
        let data = try await renderer.encode(source: source, edits: edits, options: options)
        try Task.checkCancellation()
        // 编码成功后原子替换，失败时目的地不会出现半张照片。
        try data.write(to: destination, options: .atomic)
    }
}
