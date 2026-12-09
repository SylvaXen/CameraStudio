import Foundation
import SharedContracts

/// 应用用例只依赖资产仓库契约；相机导入与本地导入复用同一提交规则。
public struct AssetImporter: Sendable {
    private let repository: any AssetRepository
    public init(repository: any AssetRepository) { self.repository = repository }
    public func importFiles(_ urls: [URL]) async throws -> [PhotoAsset] {
        var result: [PhotoAsset] = []
        for url in urls {
            result.append(try await repository.importFile(at: url, originalName: nil))
        }
        return result
    }
}
