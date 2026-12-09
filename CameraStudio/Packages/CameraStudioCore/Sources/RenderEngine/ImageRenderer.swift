import Foundation
import AVFoundation
import CoreImage
import ImageIO
import MetadataEngine
import UniformTypeIdentifiers
import SharedContracts

/// 原图解码与 JPEG 编码。Core Image 只用于 RAW 解码、应用 EXIF 方向及输出色彩空间。
public actor ImageRenderer {
    public enum PreviewOutput: Sendable { case standard, hdr, sdrProof }
    public static let exportFormats: [PhotoExportFormat] = {
        let supported = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        return PhotoExportFormat.allCases.filter { supported.contains($0.contentType.identifier) }
    }()

    private let context = CIContext(options: [.cacheIntermediates: false])
    private let outputSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let extendedSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

    private let processor = PhotoProcessing()
    private var sourceURL: URL?
    private var cachedDepth: CIImage?
    private var didReadDepth = false
    private var cachedPreview: CGImage?
    private var cachedLimit = 0

    public init() {}

    public func hasDepth(source: URL) -> Bool {
        prepare(source)
        return depth(source) != nil
    }

    public func detectedPortraitFaceCount(for source: URL) -> Int? {
        sourceURL == source ? processor.detectedPortraitFaceCount : nil
    }

    public func presetThumbnail(source: URL, preset: StudioPreset) throws -> CGImage {
        var edits = PhotoAdjustments()
        edits.preset = preset
        return try preview(source: source, edits: edits, maxDimension: 180)
    }

    public func whiteBalance(source: URL, point: PhotoPoint) throws -> (temperature: Double, tint: Double) {
        let image = try preview(source: source, maxDimension: 512)
        let color = try SpatialTools().sample(CIImage(cgImage: image), at: point) * 255
        return (max(-75, min(75, (color.x - color.z) * 0.9)),
                max(-75, min(75, (color.y - (color.x + color.z) / 2) * 0.75)))
    }

    public func automaticSettings(source: URL) throws -> (exposure: Double, temperature: Double, tint: Double) {
        let image = try preview(source: source, maxDimension: 180)
        let input = CIImage(cgImage: image)
        guard let mean = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: input, "inputExtent": CIVector(cgRect: input.extent)
        ])?.outputImage else { return (0, 0, 0) }
        var bytes = [UInt8](repeating: 0, count: 4)
        bytes.withUnsafeMutableBytes {
            context.render(mean, toBitmap: $0.baseAddress!, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBA8, colorSpace: outputSpace)
        }
        let red = Double(bytes[0]), green = Double(bytes[1]), blue = Double(bytes[2])
        let brightness = max(12, red * 0.21 + green * 0.72 + blue * 0.07)
        let exposure = max(-32, min(32, log2(118 / brightness) * 26))
        let neutral = (red + blue) / 2
        return (exposure, max(-36, min(36, (red - blue) * 0.65)), max(-28, min(28, (green - neutral) * 0.45)))
    }

    public func preview(source: URL, edits: PhotoAdjustments = .init(), showDepth: Bool = false,
                        overlayMask: PhotoMask? = nil, maxDimension: Int = 2048,
                        output: PreviewOutput = .standard) throws -> CGImage {
        try Task.checkCancellation()
        prepare(source)
        // HDR 画布和对应的 SDR 校样都需要从原图读取可用的高光数据。
        let preserveHighlights = output == .hdr || edits.hdrLimit != .off
        let hdr = preserveHighlights || edits.needsHDRCurveInput
        let bitmap = hdr ? nil : previewBitmap(source, limit: maxDimension)
        if edits == PhotoAdjustments(), !showDepth, overlayMask == nil, let bitmap { return bitmap }
        // RAW 镜头配置同样需要在原图解码时应用。
        let input: CIImage
        if !edits.lensCorrection, let bitmap { input = CIImage(cgImage: bitmap) }
        else {
            let decoded = try decode(source, lensCorrection: edits.lensCorrection, hdr: hdr)
            let ratio = min(1, Double(maxDimension) / max(decoded.extent.width, decoded.extent.height))
            input = decoded.transformed(by: CGAffineTransform(scaleX: ratio, y: ratio))
        }
        let longEdge = sourceSize(source).map { max($0.width, $0.height) } ?? max(input.extent.width, input.extent.height)
        let scale = min(1, max(input.extent.width, input.extent.height) / max(1, longEdge))
        let depth = edits.lens.enabled || showDepth || edits.masks.contains(where: { $0.kind == .depth }) ? depth(source) : nil
        let image = try render(input, edits: edits, depth: depth, scale: scale, showDepth: showDepth,
                               overlayMask: overlayMask, preserveHighlights: preserveHighlights, sdrProof: output == .sdrProof)
        let format: CIFormat = output == .hdr ? .RGBAh : .RGBA8
        let colorSpace = output == .hdr ? extendedSpace : outputSpace
        guard let result = context.createCGImage(image, from: image.extent, format: format, colorSpace: colorSpace) else {
            throw StudioError.invalidImage
        }
        try Task.checkCancellation()
        return result
    }

    public func jpeg(source: URL, edits: PhotoAdjustments = .init(), metadataPolicy: ExportMetadataPolicy = .preserve) throws -> Data {
        var options = PhotoExportOptions()
        options.metadataPolicy = metadataPolicy
        do { return try encode(source: source, edits: edits, options: options) }
        catch StudioError.photoEncodingFailed { throw StudioError.jpegEncodingFailed }
    }

    public func exportPreview(source: URL, edits: PhotoAdjustments, banner: CaptureBannerOptions?,
                              emptyBannerText: String? = nil) throws -> (CGImage, Bool) {
        let photo = try preview(source: source, edits: edits, maxDimension: 900, output: .sdrProof)
        guard let banner else { return (photo, true) }
        var lines = ImageMetadata.captureBannerLines(source: source, options: banner)
        let hasContent = !lines.isEmpty
        // 仅预览允许展示示意文字，导出仍使用真实拍摄字段和用户输入。
        if !hasContent, let emptyBannerText { lines = [emptyBannerText] }
        guard !lines.isEmpty else { return (photo, false) }
        let image = try CaptureBannerRenderer.apply(to: CIImage(cgImage: photo), lines: lines, options: banner, colorSpace: outputSpace)
        guard let result = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: outputSpace) else {
            throw StudioError.photoEncodingFailed
        }
        return (result, hasContent)
    }

    public func encode(source: URL, edits: PhotoAdjustments, options: PhotoExportOptions) throws -> Data {
        try Task.checkCancellation()
        guard Self.exportFormats.contains(options.format) else { throw StudioError.photoEncodingFailed }
        prepare(source)
        let preserveHighlights = edits.hdrLimit != .off
        let input = try decode(source, lensCorrection: edits.lensCorrection, hdr: preserveHighlights || edits.needsHDRCurveInput)
        let depth = edits.lens.enabled || edits.masks.contains(where: { $0.kind == .depth }) ? depth(source) : nil
        var image = try render(input, edits: edits, depth: depth, scale: 1, showDepth: false,
                               preserveHighlights: preserveHighlights, sdrProof: true)
        if let banner = options.banner {
            let lines = ImageMetadata.captureBannerLines(source: source, options: banner)
            image = try CaptureBannerRenderer.apply(to: image, lines: lines, options: banner, colorSpace: outputSpace)
        }
        guard let bitmap = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: outputSpace) else {
            throw StudioError.photoEncodingFailed
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, options.format.contentType.identifier as CFString, 1, nil) else {
            throw StudioError.photoEncodingFailed
        }
        var properties = ImageMetadata.exportProperties(source: source, policy: options.metadataPolicy,
                                                        width: bitmap.width, height: bitmap.height)
        if options.format.supportsQuality {
            let quality = options.quality.isFinite ? min(1, max(0.1, options.quality)) : 0.92
            properties[kCGImageDestinationLossyCompressionQuality as String] = quality
        }
        CGImageDestinationAddImage(destination, bitmap, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw StudioError.photoEncodingFailed }
        try Task.checkCancellation()
        return data as Data
    }

    private func render(_ input: CIImage, edits: PhotoAdjustments, depth: CIImage?, scale: Double, showDepth: Bool,
                        overlayMask: PhotoMask? = nil, preserveHighlights: Bool, sdrProof: Bool) throws -> CIImage {
        let image = try processor.apply(input, edits: edits, depth: depth, scale: scale, showDepth: showDepth,
                                        overlayMask: overlayMask, preserveHighlights: preserveHighlights)
        let limited = processor.limitHDR(image, limit: edits.hdrLimit)
        return sdrProof && !showDepth ? processor.prepareSDR(limited, edits: edits, scale: scale) : limited
    }

    private func previewBitmap(_ source: URL, limit: Int) -> CGImage? {
        if cachedLimit == limit, let cachedPreview { return cachedPreview }
        guard let input = CGImageSourceCreateWithURL(source as CFURL, nil) else { return nil }
        let bitmap = CGImageSourceCreateThumbnailAtIndex(input, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
        cachedPreview = bitmap
        cachedLimit = limit
        return bitmap
    }

    private func sourceSize(_ source: URL) -> CGSize? {
        guard let input = CGImageSourceCreateWithURL(source as CFURL, nil),
              let values = CGImageSourceCopyPropertiesAtIndex(input, 0, nil) as? [CFString: Any],
              let width = values[kCGImagePropertyPixelWidth] as? Int,
              let height = values[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: width, height: height)
    }

    private func prepare(_ source: URL) {
        guard source != sourceURL else { return }
        sourceURL = source
        processor.clearSourceCache()
        cachedDepth = nil
        didReadDepth = false
        cachedPreview = nil
        cachedLimit = 0
    }

    private func depth(_ source: URL) -> CIImage? {
        if didReadDepth { return cachedDepth }
        didReadDepth = true
        guard let image = CGImageSourceCreateWithURL(source as CFURL, nil) else { return nil }
        let types = [kCGImageAuxiliaryDataTypeDepth, kCGImageAuxiliaryDataTypeDisparity]
        guard let info = types.lazy.compactMap({
            CGImageSourceCopyAuxiliaryDataInfoAtIndex(image, 0, $0) as? [AnyHashable: Any]
        }).first, let data = try? AVDepthData(fromDictionaryRepresentation: info) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any]
        let raw = properties?[kCGImagePropertyOrientation] as? UInt32 ?? 1
        let orientation = CGImagePropertyOrientation(rawValue: raw) ?? .up
        let buffer = data.applyingExifOrientation(orientation).converting(toDepthDataType: kCVPixelFormatType_DepthFloat32).depthDataMap
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: Float.self) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let row = CVPixelBufferGetBytesPerRow(buffer) / MemoryLayout<Float>.stride
        let samples = (0..<height).flatMap { y in (0..<width).map { x in bytes[y * row + x] } }
        let valid = samples.filter { $0.isFinite && $0 > 0 }.sorted()
        guard let first = valid.first, valid.count > 1 else { return nil }
        let low = valid[Int(Double(valid.count - 1) * 0.02)]
        let high = valid[Int(Double(valid.count - 1) * 0.98)]
        let span = max(0.001, high - max(first, low))
        // Core Image 位图按下到上存储，深度缓冲区按相机的上到下存储。
        var normalized = [UInt8]()
        normalized.reserveCapacity(width * height)
        for y in (0..<height).reversed() {
            for x in 0..<width {
                let value = samples[y * width + x]
                normalized.append(value.isFinite && value > 0 ? UInt8(clamp(Double((value - low) / span)) * 255) : 255)
            }
        }
        cachedDepth = CIImage(bitmapData: Data(normalized), bytesPerRow: width, size: CGSize(width: width, height: height),
                              format: .L8, colorSpace: nil)
        return cachedDepth
    }

    private func decode(_ source: URL, lensCorrection: Bool, hdr: Bool) throws -> CIImage {
        let decoded: CIImage?
        if let input = CGImageSourceCreateWithURL(source as CFURL, nil),
           let identifier = CGImageSourceGetType(input),
           UTType(identifier as String)?.conforms(to: .rawImage) == true {
            let raw = CIRAWFilter(imageURL: source, options: nil)
            if let raw, raw.isLensCorrectionSupported { raw.isLensCorrectionEnabled = lensCorrection }
            decoded = raw?.outputImage
        } else {
            var options: [CIImageOption: Any] = [.applyOrientationProperty: true]
            if hdr { options[.expandToHDR] = true }
            decoded = CIImage(contentsOf: source, options: options)
        }
        guard let decoded, !decoded.extent.isEmpty, !decoded.extent.isInfinite else { throw StudioError.invalidImage }
        return decoded
    }
}
