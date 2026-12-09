import Foundation

/// 文档选择器返回的外部 URL 授权由平台管理，不进入共享业务层。
@MainActor
public enum iPadFileAccess {
    public static func withAccess<T>(_ urls: [URL], operation: @MainActor () async throws -> T) async rethrows -> T {
        let granted = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { granted.forEach { $0.stopAccessingSecurityScopedResource() } }
        return try await operation()
    }
}
