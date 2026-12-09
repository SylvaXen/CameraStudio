import Foundation
import CoreGraphics
import ImageIO
import SharedContracts

/// 原图缩略图独立于当前大图预览，串行解码并限制缓存，避免图库一次加载全部原图。
actor ThumbnailStore {
    private var cache: [UUID: CGImage] = [:]
    private var recency: [UUID] = []
    func load(assetID: UUID, url: URL) throws -> CGImage {
        try Task.checkCancellation()
        if let image = cache[assetID] { touch(assetID); return image }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 256,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw StudioError.invalidImage }
        try Task.checkCancellation()
        cache[assetID] = image; touch(assetID)
        if recency.count > 80 { cache.removeValue(forKey: recency.removeFirst()) }
        return image
    }
    private func touch(_ id: UUID) { recency.removeAll { $0 == id }; recency.append(id) }
}
