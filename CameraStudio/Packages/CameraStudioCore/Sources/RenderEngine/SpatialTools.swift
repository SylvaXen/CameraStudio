import CoreImage
import CoreGraphics
import Foundation
import SharedContracts
import Vision

/// 局部处理共享原图坐标。语义结果按当前原图缓存，拖动参数时复用识别结果。
final class SpatialTools {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let gray = CGColorSpaceCreateDeviceGray()
    private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    private var instances: VNInstanceMaskObservation?
    private var instanceHandler: VNImageRequestHandler?
    private var didDetect = false
    private var semantic: [String: CIImage] = [:]

    func clear() {
        instances = nil
        instanceHandler = nil
        didDetect = false
        semantic.removeAll()
    }

    func sample(_ image: CIImage, at point: PhotoPoint) throws -> SIMD3<Double> {
        try Task.checkCancellation()
        let p = position(point, in: image.extent)
        let rect = CGRect(x: p.x - 2, y: p.y - 2, width: 5, height: 5).intersection(image.extent)
        guard let average = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: image, "inputExtent": CIVector(cgRect: rect)
        ])?.outputImage else { return SIMD3(repeating: 0.5) }
        var bytes = [UInt8](repeating: 0, count: 4)
        bytes.withUnsafeMutableBytes {
            context.render(average, toBitmap: $0.baseAddress!, rowBytes: 4,
                           bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: rgb)
        }
        return SIMD3(Double(bytes[0]), Double(bytes[1]), Double(bytes[2])) / 255
    }

    func applyMasks(_ input: CIImage, source: CIImage, depth: CIImage?, masks: [PhotoMask]) throws -> CIImage {
        var output = input
        for mask in masks {
            try Task.checkCancellation()
            guard mask.exposure != 0 || mask.saturation != 0 || mask.contrast != 0 else { continue }
            guard var selection = try maskImage(mask, source: source, depth: depth) else { continue }
            if mask.inverted { selection = filter("CIColorInvert", selection, [:]) }
            var adjusted = output
            if mask.exposure != 0 { adjusted = filter("CIExposureAdjust", output, ["inputEV": mask.exposure / 20]) }
            adjusted = filter("CIColorControls", adjusted, [
                "inputSaturation": 1 + mask.saturation / 100,
                "inputContrast": 1 + mask.contrast / 130
            ])
            output = blend(adjusted, over: output, mask: selection)
        }
        return output
    }

    func highlightMask(_ mask: PhotoMask, over image: CIImage, source: CIImage, depth: CIImage?) throws -> CIImage {
        guard var region = try maskImage(mask, source: source, depth: depth) else { return image }
        if mask.inverted { region = filter("CIColorInvert", region, [:]) }
        let tint = CIImage(color: CIColor(red: 1, green: 0.17, blue: 0.2, alpha: 0.38)).cropped(to: image.extent)
        let painted = tint.composited(over: image)
        return blend(painted, over: image, mask: region)
    }

    private func maskImage(_ mask: PhotoMask, source: CIImage, depth: CIImage?) throws -> CIImage? {
        let extent = source.extent
        switch mask.kind {
        case .brush:
            guard !mask.strokes.isEmpty else { return nil }
            return brushMask(mask.strokes, in: extent)
        case .linear, .radial:
            guard let start = mask.start, let end = mask.end else { return nil }
            let a = position(start, in: extent), b = position(end, in: extent)
            let length = hypot(a.x - b.x, a.y - b.y)
            guard length >= 1 else { return nil }
            if mask.kind == .linear {
                return CIFilter(name: "CILinearGradient", parameters: [
                    "inputPoint0": CIVector(cgPoint: a), "inputPoint1": CIVector(cgPoint: b),
                    "inputColor0": CIColor.white, "inputColor1": CIColor.black
                ])?.outputImage?.cropped(to: extent)
            }
            return radial(in: extent, center: a, inner: length * 0.55, outer: length)
        case .color:
            guard let point = mask.start else { return nil }
            let color = try sample(source, at: point)
            // 取样值来自显示 sRGB，内核在同一显示空间求颜色距离。
            return colorRangeKernel?.apply(extent: extent, arguments: [
                source, CIVector(x: color.x, y: color.y, z: color.z),
                CGFloat(max(0.025, (mask.high - mask.low) / 130))
            ])
        case .luminance, .depth:
            let image: CIImage
            if mask.kind == .depth {
                guard let depth else { return nil }
                image = fit(depth, to: extent)
            } else { image = source }
            return rangeKernel?.apply(extent: extent, arguments: [
                image, CGFloat(mask.low / 100), CGFloat(mask.high / 100)
            ])
        case .subject, .background, .object, .people, .sky, .landscape:
            return try semanticMask(mask.kind, point: mask.start, source: source)
        }
    }

    func retouch(_ input: CIImage, source: CIImage, strokes: [RetouchStroke]) throws -> CIImage {
        var output = input
        let extent = input.extent
        for operation in strokes {
            try Task.checkCancellation()
            guard let first = operation.stroke.points.first else { continue }
            var selection = brushMask([operation.stroke], in: extent)
            if operation.detectObject, var object = try semanticMask(.object, point: first, source: source) {
                if operation.personOnly == true, let people = try semanticMask(.people, point: nil, source: source) {
                    object = filter("CIMultiplyCompositing", object, [kCIInputBackgroundImageKey: people]).cropped(to: extent)
                }
                selection = filter("CIMaximumCompositing", selection, [kCIInputBackgroundImageKey: feather(object, radius: 2)])
            }
            let offset = max(0.025, operation.stroke.size / 110)
            let sourcePoint = operation.source ?? PhotoPoint(clamp(first.x + (first.x > 0.5 ? -offset : offset)), first.y)
            let a = position(first, in: extent), b = position(sourcePoint, in: extent)
            let patch = output.clampedToExtent().transformed(by: CGAffineTransform(translationX: a.x - b.x, y: a.y - b.y)).cropped(to: extent)
            let replacement: CIImage
            if operation.mode == .clone {
                replacement = patch
            } else {
                // 修复保留来源纹理，并用周围像素低频色调减少接缝。
                let radius = max(2, min(extent.width, extent.height) * operation.stroke.size / 360)
                let blurredSource = feather(patch, radius: radius)
                let blurredTarget = feather(output, radius: radius * 1.4)
                let mix = operation.mode == .heal ? 0.75 : 0.5
                replacement = healKernel?.apply(extent: extent, arguments: [patch, blurredSource, blurredTarget, mix]) ?? patch
            }
            output = blend(replacement, over: output, mask: selection)
        }
        return output
    }

    func lensBlur(_ input: CIImage, source: CIImage, depth: CIImage?, settings: LensEffect,
                  scale: Double, showDepth: Bool) throws -> CIImage {
        let extent = input.extent
        let map: CIImage
        if let depth {
            map = fit(depth, to: extent)
        } else {
            // 普通平面照片用用户设置的焦点和径向距离建模，独立于真实深度附件。
            let focus = position(settings.focus ?? PhotoPoint(0.5, 0.47), in: extent)
            let radius = hypot(extent.width, extent.height) * 0.55
            map = filter("CIColorInvert", radial(in: extent, center: focus, inner: 0, outer: radius), [:])
        }
        if showDepth { return map }
        guard settings.amount > 0 else { return input }
        var blurMask: CIImage
        if depth != nil {
            let depthAtFocus = try settings.focus.map { try sample(map, at: $0).x }
            let center = depthAtFocus ?? (settings.start + settings.end) / 200
            let halfWidth = max(0.01, (settings.end - settings.start) / 200)
            let low = depthAtFocus == nil ? settings.start / 100 : clamp(center - halfWidth)
            let high = depthAtFocus == nil ? settings.end / 100 : clamp(center + halfWidth)
            let focus = rangeKernel?.apply(extent: extent, arguments: [map, low, high]) ?? map
            blurMask = filter("CIColorInvert", focus, [:])
        } else {
            let center = position(settings.focus ?? PhotoPoint(0.5, 0.47), in: extent)
            let radius = hypot(extent.width, extent.height) * 0.55
            // 手动焦点永远清晰，近端控制清晰半径，远端定义进入完全虚化的位置。
            let inner = radius * settings.start / 100
            let outer = max(inner + 1, radius * settings.end / 100)
            blurMask = filter("CIColorInvert", radial(in: extent, center: center, inner: inner, outer: outer), [:])
        }
        for stroke in settings.refinements {
            var paint = brushMask([PhotoStroke(points: stroke.points, size: stroke.size,
                feather: stroke.feather, flow: stroke.flow)], in: extent)
            if settings.automaticMask == true, let point = stroke.points.first {
                var color = PhotoMask(kind: .color)
                color.start = point
                color.low = 25; color.high = 50
                if let selection = try maskImage(color, source: source, depth: depth) {
                    paint = filter("CIMultiplyCompositing", paint, [kCIInputBackgroundImageKey: selection]).cropped(to: extent)
                }
            }
            blurMask = filter(stroke.subtract ? "CIMultiplyCompositing" : "CIMaximumCompositing", blurMask, [
                kCIInputBackgroundImageKey: stroke.subtract ? filter("CIColorInvert", paint, [:]) : paint
            ]).cropped(to: extent)
        }
        let radius = max(1, min(75, settings.amount * 0.64 * scale))
        let lifted = highlightKernel?.apply(extent: extent, arguments: [input, settings.boost / 100]) ?? input
        let clamped = lifted.clampedToExtent()
        let blurred: CIImage
        switch settings.shape {
        case .circle: blurred = filter("CIDiscBlur", clamped, ["inputRadius": radius])
        case .soft: blurred = filter("CIGaussianBlur", clamped, ["inputRadius": radius * 0.8])
        case .polygon:
            // 六个方向的偏移样点近似多边形光圈，中心轻柔化避免明显分块。
            let soft = filter("CIGaussianBlur", clamped, ["inputRadius": radius * 0.32]).cropped(to: extent)
            let directionImages = (0..<6).map { index -> CIImage in
                let angle = Double(index) * .pi / 3
                return soft.clampedToExtent().transformed(by:
                    CGAffineTransform(translationX: cos(angle) * radius * 0.55, y: sin(angle) * radius * 0.55)
                ).cropped(to: extent)
            }
            blurred = polygonKernel?.apply(extent: extent, arguments: directionImages + [soft]) ?? soft
        case .ring:
            let a = filter("CIDiscBlur", clamped, ["inputRadius": radius]).cropped(to: extent)
            let b = filter("CIDiscBlur", clamped, ["inputRadius": radius * 0.63]).cropped(to: extent)
            blurred = ringKernel?.apply(extent: extent, arguments: [a, b]) ?? a
        case .oval:
            blurred = filter("CIMotionBlur", clamped, ["inputRadius": radius, "inputAngle": 0])
                .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": radius * 0.32])
        }
        let output: CIImage
        if settings.catEye > 0 {
            let directional = filter("CIMotionBlur", clamped, ["inputRadius": radius * 1.3, "inputAngle": 0.25]).cropped(to: extent)
            let edge = radial(in: extent, center: CGPoint(x: extent.midX, y: extent.midY), inner: 0, outer: hypot(extent.width, extent.height) * 0.55)
            let edgeMask = filter("CIColorInvert", edge, [:])
            let strength = filter("CIColorMatrix", edgeMask, [
                "inputRVector": CIVector(x: settings.catEye / 100, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: settings.catEye / 100, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: settings.catEye / 100, w: 0)
            ])
            output = blend(directional, over: blurred.cropped(to: extent), mask: strength)
        } else { output = blurred.cropped(to: extent) }
        return blend(output, over: input, mask: blurMask)
    }

    private func semanticMask(_ kind: MaskKind, point: PhotoPoint?, source: CIImage) throws -> CIImage? {
        let extent = source.extent
        if kind == .sky || kind == .landscape {
            guard let sky = skyKernel?.apply(extent: extent, arguments: [source, extent.minY, extent.height]) else { return nil }
            return kind == .sky ? sky : filter("CIColorInvert", sky, [:])
        }
        if kind == .people {
            if let cached = semantic["people"] { return fit(cached, to: extent) }
            guard let bitmap = detectionImage(source) else { return nil }
            let request = VNGeneratePersonSegmentationRequest()
            request.qualityLevel = .balanced
            request.outputPixelFormat = kCVPixelFormatType_OneComponent8
            guard (try? VNImageRequestHandler(cgImage: bitmap).perform([request])) != nil else { return nil }
            guard let result = request.results?.first else { return nil }
            let image = CIImage(cvPixelBuffer: result.pixelBuffer, options: [.colorSpace: NSNull()])
            semantic["people"] = image
            return fit(image, to: extent)
        }
        if !didDetect {
            guard let bitmap = detectionImage(source) else { return nil }
            let handler = VNImageRequestHandler(cgImage: bitmap)
            let request = VNGenerateForegroundInstanceMaskRequest()
            guard (try? handler.perform([request])) != nil else { didDetect = true; return nil }
            instances = request.results?.first
            instanceHandler = handler
            didDetect = true
        }
        guard let instances, let handler = instanceHandler else { return nil }
        var ids = instances.allInstances
        if kind == .object {
            guard let point, let label = instanceLabel(instances.instanceMask, point: point), label > 0 else { return nil }
            ids = IndexSet(integer: label)
        }
        guard !ids.isEmpty else { return nil }
        let key = ids.map(String.init).joined(separator: ",")
        let mask: CIImage
        if let cached = semantic[key] { mask = cached }
        else {
            guard let buffer = try? instances.generateScaledMaskForImage(forInstances: ids, from: handler) else { return nil }
            mask = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
            if semantic.count < 16 { semantic[key] = mask }
        }
        let fitted = fit(mask, to: extent)
        return kind == .background ? filter("CIColorInvert", fitted, [:]) : fitted
    }

    private func detectionImage(_ source: CIImage) -> CGImage? {
        let extent = source.extent
        let scale = min(1, 768 / max(extent.width, extent.height))
        let image = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: rgb)
    }

    private func instanceLabel(_ buffer: CVPixelBuffer, point: PhotoPoint) -> Int? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent8 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let x = min(w - 1, Int(clamp(point.x) * Double(w))), y = min(h - 1, Int(clamp(point.y) * Double(h)))
        return Int(bytes[y * CVPixelBufferGetBytesPerRow(buffer) + x])
    }

    private func brushMask(_ strokes: [PhotoStroke], in extent: CGRect) -> CIImage {
        let resolution = min(1, 1024 / max(extent.width, extent.height))
        let width = max(1, Int(extent.width * resolution)), height = max(1, Int(extent.height * resolution))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            return CIImage(color: .black).cropped(to: extent)
        }
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setLineCap(.round); ctx.setLineJoin(.round)
        for stroke in strokes {
            let points = stroke.points.map { CGPoint(x: clamp($0.x) * Double(width), y: (1 - clamp($0.y)) * Double(height)) }
            guard let first = points.first else { continue }
            let diameter = max(1, min(width, height) * Int(max(1, stroke.size)) / 110)
            let softness = clamp(stroke.feather / 100)
            // 同心带形成羽化边缘，笔划只栅格化到有限尺寸蒙版。
            for level in (1...6).reversed() {
                let t = Double(level) / 6
                let line = CGFloat(diameter) * (1 - softness + softness * t)
                let alpha = CGFloat(clamp(stroke.flow / 100) * (level == 1 ? 1 : 0.15))
                let ink: CGFloat = stroke.subtract ? 0 : 1
                ctx.setStrokeColor(gray: ink, alpha: alpha); ctx.setFillColor(gray: ink, alpha: alpha)
                if points.allSatisfy({ $0 == first }) {
                    ctx.fillEllipse(in: CGRect(x: first.x - line / 2, y: first.y - line / 2, width: line, height: line))
                } else {
                    ctx.setLineWidth(line)
                    ctx.beginPath(); ctx.addLines(between: points); ctx.strokePath()
                }
            }
        }
        guard let bitmap = ctx.makeImage() else { return CIImage(color: .black).cropped(to: extent) }
        return fit(CIImage(cgImage: bitmap, options: [.colorSpace: NSNull()]), to: extent)
    }

    private func fit(_ image: CIImage, to bounds: CGRect) -> CIImage {
        let rect = image.extent
        let normalized = image.transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        return normalized.transformed(by: CGAffineTransform(scaleX: bounds.width / rect.width, y: bounds.height / rect.height))
            .transformed(by: CGAffineTransform(translationX: bounds.minX, y: bounds.minY)).cropped(to: bounds)
    }
    private func position(_ point: PhotoPoint, in bounds: CGRect) -> CGPoint {
        CGPoint(x: bounds.minX + clamp(point.x) * bounds.width, y: bounds.maxY - clamp(point.y) * bounds.height)
    }
    private func radial(in bounds: CGRect, center: CGPoint, inner: CGFloat, outer: CGFloat) -> CIImage {
        CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(cgPoint: center), "inputRadius0": inner, "inputRadius1": outer,
            "inputColor0": CIColor.white, "inputColor1": CIColor.black
        ])?.outputImage?.cropped(to: bounds) ?? CIImage(color: .black).cropped(to: bounds)
    }
    private func blend(_ top: CIImage, over bottom: CIImage, mask: CIImage) -> CIImage {
        filter("CIBlendWithMask", top, [kCIInputBackgroundImageKey: bottom, "inputMaskImage": mask]).cropped(to: bottom.extent)
    }
    private func feather(_ image: CIImage, radius: CGFloat) -> CIImage {
        filter("CIGaussianBlur", image.clampedToExtent(), ["inputRadius": radius]).cropped(to: image.extent)
    }

    private let rangeKernel = PhotoKernel.range.loadIfAvailable()
    private let colorRangeKernel = PhotoKernel.colorRange.loadIfAvailable()
    private let skyKernel = PhotoKernel.sky.loadIfAvailable()
    private let healKernel = PhotoKernel.heal.loadIfAvailable()
    private let highlightKernel = PhotoKernel.lensHighlights.loadIfAvailable()
    private let polygonKernel = PhotoKernel.polygon.loadIfAvailable()
    private let ringKernel = PhotoKernel.ring.loadIfAvailable()
}
