import CoreGraphics
import CoreImage
import Foundation
import SharedContracts
import Vision

/// Vision 运行于设备端。以归一化坐标缓存面部特征，预览与全尺寸导出共享定位。
final class PortraitTools {
    enum Region: CaseIterable {
        case skin, eyes, underEyes, lips, teeth
    }

    struct Face {
        var bounds: CGRect
        var contour: [CGPoint] = []
        var eyes: [[CGPoint]] = []
        var brows: [[CGPoint]] = []
        var outerLips: [CGPoint] = []
        var innerLips: [CGPoint] = []
    }

    private let context = CIContext(options: [.cacheIntermediates: false])
    private let rangeKernel = PhotoKernel.range.loadIfAvailable()
    private let recognize: ((CIImage) -> [Face])?
    private var faces: [Face]?
    private var lensCorrection: Bool?
    private var masks: [Region: CIImage] = [:]
    var faceCount: Int? { faces?.count }

    init(recognize: ((CIImage) -> [Face])? = nil) { self.recognize = recognize }

    func clear() {
        faces = nil
        lensCorrection = nil
        masks.removeAll()
    }

    func apply(to source: CIImage, edits: PhotoAdjustments) throws -> CIImage {
        guard edits.hasPortraitAdjustments else { return source }
        if lensCorrection != edits.lensCorrection {
            clear()
            lensCorrection = edits.lensCorrection
        }
        if faces == nil {
            let detected = recognize?(source) ?? detectFaces(source)
            try Task.checkCancellation()
            faces = detected
        }
        guard let faces, !faces.isEmpty else { return source }
        let extent = source.extent
        func amount(_ control: PortraitControl) -> Double {
            let value = edits[portrait: control]
            return value.isFinite ? min(1, max(control == .warmth ? -1 : 0, value / 100)) : 0
        }

        var image = source
        let skinControls: [PortraitControl] = [.smoothing, .skinLight, .warmth, .redness, .shine]
        if skinControls.contains(where: { amount($0) != 0 }), let skin = mask(.skin, faces: faces, in: extent) {
            var skinImage = image
            let smoothing = amount(.smoothing)
            if smoothing > 0 {
                // 降噪保留边缘，再按强度混合回原图，避免强调整时抹掉全部纹理。
                let soft = filter("CINoiseReduction", skinImage, ["inputNoiseLevel": 0.09, "inputSharpness": 0.30])
                skinImage = blend(soft, over: skinImage, mask: CIImage(color: CIColor(
                    red: smoothing * 0.82, green: smoothing * 0.82, blue: smoothing * 0.82)).cropped(to: extent))
            }
            let warmth = amount(.warmth)
            let redness = amount(.redness) * 0.21
            if warmth != 0 || redness > 0 {
                skinImage = filter("CIColorMatrix", skinImage, [
                    "inputRVector": CIVector(x: 1 + warmth * 0.12 - redness, y: redness * 0.75, z: redness * 0.25, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 1 - warmth * 0.18, w: 0)
                ])
            }
            let shine = amount(.shine)
            if shine > 0 {
                skinImage = filter("CIHighlightShadowAdjust", skinImage, [
                    "inputHighlightAmount": 1 - shine * 0.55, "inputShadowAmount": 0
                ])
            }
            let light = amount(.skinLight)
            if light > 0 { skinImage = filter("CIExposureAdjust", skinImage, ["inputEV": light * 0.55]) }
            image = blend(skinImage, over: image, mask: skin)
        }

        let underEye = amount(.underEye)
        if underEye > 0, let shadow = mask(.underEyes, faces: faces, in: extent) {
            let lift = filter("CIHighlightShadowAdjust", image, ["inputShadowAmount": underEye * 0.68])
            image = blend(lift, over: image, mask: shadow)
        }
        let eyeLight = amount(.eyeLight), detail = amount(.eyeDetail)
        if (eyeLight > 0 || detail > 0), let eyes = mask(.eyes, faces: faces, in: extent) {
            var enhanced = image
            if eyeLight > 0 { enhanced = filter("CIExposureAdjust", enhanced, ["inputEV": eyeLight * 0.42]) }
            if detail > 0 { enhanced = filter("CISharpenLuminance", enhanced, ["inputSharpness": detail * 0.85]) }
            image = blend(enhanced, over: image, mask: eyes)
        }
        let whitening = amount(.teeth)
        if whitening > 0, let mouth = mask(.teeth, faces: faces, in: extent),
           let lightAreas = rangeKernel?.apply(extent: extent, arguments: [source, CGFloat(0.24), CGFloat(1.2)]) {
            // 只处理张口区域中的较亮部分，唇线和口腔暗部保留原来的颜色。
            let teeth = filter("CIMultiplyCompositing", mouth, [kCIInputBackgroundImageKey: lightAreas])
            let neutral = filter("CIColorControls", image, ["inputSaturation": 1 - whitening * 0.75])
            let lifted = filter("CIExposureAdjust", neutral, ["inputEV": whitening * 0.30])
            image = blend(lifted, over: image, mask: teeth)
        }
        let lips = amount(.lipColor)
        if lips > 0, let lipMask = mask(.lips, faces: faces, in: extent) {
            let tinted = filter("CIColorControls", image, ["inputSaturation": 1 + lips * 0.48])
            image = blend(tinted, over: image, mask: lipMask)
        }
        return image
    }

    private func detectFaces(_ image: CIImage) -> [Face] {
        let size = image.extent.size
        let factor = min(1, 1024 / max(size.width, size.height))
        let sample = image.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
        guard let bitmap = context.createCGImage(sample, from: sample.extent, format: .RGBA8,
                                                  colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return [] }
        let request = VNDetectFaceLandmarksRequest()
        guard (try? VNImageRequestHandler(cgImage: bitmap, orientation: .up).perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { observation in
            let bounds = observation.boundingBox
            guard bounds.width > 0.02, bounds.height > 0.02, let landmarks = observation.landmarks else { return nil }
            func points(_ feature: VNFaceLandmarkRegion2D?) -> [CGPoint] {
                (feature?.normalizedPoints ?? []).map { point in
                    CGPoint(x: bounds.minX + point.x * bounds.width, y: bounds.minY + point.y * bounds.height)
                }
            }
            return Face(bounds: bounds, contour: points(landmarks.faceContour),
                        eyes: [points(landmarks.leftEye), points(landmarks.rightEye)].filter { $0.count >= 3 },
                        brows: [points(landmarks.leftEyebrow), points(landmarks.rightEyebrow)].filter { $0.count >= 2 },
                        outerLips: points(landmarks.outerLips), innerLips: points(landmarks.innerLips))
        }
    }

    private func mask(_ region: Region, faces: [Face], in extent: CGRect) -> CIImage? {
        let reference: CIImage
        if let stored = masks[region] { reference = stored }
        else {
            guard let raster = makeMask(region, faces: faces, size: extent.size) else { return nil }
            masks[region] = raster
            reference = raster
        }
        return reference.transformed(by: CGAffineTransform(scaleX: extent.width / reference.extent.width,
                                                            y: extent.height / reference.extent.height))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY)).cropped(to: extent)
    }

    private func makeMask(_ region: Region, faces: [Face], size: CGSize) -> CIImage? {
        let scale = 960 / max(size.width, size.height)
        let width = max(1, Int(size.width * scale)), height = max(1, Int(size.height * scale))
        guard let drawing = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        drawing.setFillColor(gray: 0, alpha: 1)
        drawing.fill(bounds)
        drawing.scaleBy(x: CGFloat(width), y: CGFloat(height))
        func fill(_ points: [CGPoint]) {
            guard points.count >= 3 else { return }
            drawing.beginPath()
            drawing.addLines(between: points)
            drawing.closePath()
            drawing.fillPath()
        }
        for face in faces {
            let box = face.bounds
            drawing.setFillColor(gray: 1, alpha: 1)
            switch region {
            case .skin:
                drawing.saveGState()
                // 下颌跟随轮廓，上缘收进发际。眼、眉和唇用黑色从蒙版中扣除。
                if face.contour.count > 5, let first = face.contour.first, let last = face.contour.last {
                    let path = CGMutablePath()
                    path.addLines(between: face.contour)
                    let top = CGPoint(x: box.midX, y: box.maxY - box.height * 0.07)
                    path.addQuadCurve(to: top, control: CGPoint(x: last.x, y: top.y))
                    path.addQuadCurve(to: first, control: CGPoint(x: first.x, y: top.y))
                    path.closeSubpath()
                    drawing.addPath(path)
                    drawing.clip()
                }
                let ellipse = box.insetBy(dx: box.width * 0.025, dy: -box.height * 0.025)
                drawing.fillEllipse(in: ellipse)
                drawing.setFillColor(gray: 0, alpha: 1)
                for eye in face.eyes { drawing.fillEllipse(in: featureRect(eye).insetBy(dx: -box.width * 0.033, dy: -box.height * 0.025)) }
                for brow in face.brows { drawing.fillEllipse(in: featureRect(brow).insetBy(dx: -box.width * 0.017, dy: -box.height * 0.017)) }
                if face.outerLips.count >= 3 {
                    drawing.fillEllipse(in: featureRect(face.outerLips).insetBy(dx: -box.width * 0.015, dy: -box.height * 0.012))
                }
                drawing.restoreGState()
            case .eyes:
                face.eyes.forEach(fill)
            case .underEyes:
                for eye in face.eyes {
                    let rect = featureRect(eye)
                    let height = box.height * 0.076
                    drawing.fillEllipse(in: CGRect(x: rect.minX, y: rect.minY - height * 1.10,
                                                   width: rect.width, height: height))
                }
            case .lips:
                fill(face.outerLips)
                drawing.setFillColor(gray: 0, alpha: 1)
                fill(face.innerLips)
            case .teeth:
                if face.innerLips.count >= 3, featureRect(face.innerLips).height > box.height * 0.025 {
                    fill(face.innerLips)
                }
            }
        }
        guard let bitmap = drawing.makeImage() else { return nil }
        let image = CIImage(cgImage: bitmap, options: [.colorSpace: NSNull()])
        let feather = region == .skin ? 3.2 : (region == .underEyes ? 2.2 : 0.9)
        return filter("CIGaussianBlur", image, ["inputRadius": feather]).cropped(to: bounds)
    }

    private func featureRect(_ points: [CGPoint]) -> CGRect {
        points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    private func blend(_ top: CIImage, over bottom: CIImage, mask: CIImage) -> CIImage {
        filter("CIBlendWithMask", top, [kCIInputBackgroundImageKey: bottom, "inputMaskImage": mask])
            .cropped(to: bottom.extent)
    }

    private func filter(_ name: String, _ image: CIImage, _ parameters: [String: Any]) -> CIImage {
        image.applyingFilter(name, parameters: parameters)
    }
}
