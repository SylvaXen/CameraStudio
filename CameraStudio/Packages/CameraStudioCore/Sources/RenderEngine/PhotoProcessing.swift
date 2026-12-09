import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics
import Foundation
import SharedContracts

/// 编辑顺序固定。先校正与清理，再完成全局色调、局部蒙版、景深和输出裁剪。
final class PhotoProcessing {
    private let workingColor = CGColorSpace(name: CGColorSpace.sRGB)!
    private let spatial = SpatialTools()
    private let portraits = PortraitTools()
    private var lastColor: ColorSignature?
    private var lastCube: Data?
    var detectedPortraitFaceCount: Int? { portraits.faceCount }

    func clearSourceCache() {
        spatial.clear()
        portraits.clear()
    }

    func apply(_ source: CIImage, edits: PhotoAdjustments, depth: CIImage?, scale: Double, showDepth: Bool,
               overlayMask: PhotoMask? = nil, preserveHighlights: Bool = false) throws -> CIImage {
        try Task.checkCancellation()
        if edits == PhotoAdjustments() && !showDepth && overlayMask == nil { return source }
        let bounds = source.extent
        // 先在未经镜头形变和裁剪的画幅处理面部，蒙版会随整张照片一起变换。
        var image = try portraits.apply(to: source, edits: edits)
        if edits.lensCorrection, edits[.distortion] != 0 {
            image = filter("CIPinchDistortion", image.clampedToExtent(), [
                "inputCenter": CIVector(x: bounds.midX, y: bounds.midY),
                "inputRadius": max(bounds.width, bounds.height) * 0.74,
                "inputScale": edits[.distortion] / 210
            ]).cropped(to: bounds)
        }
        if edits.chromaticCorrection {
            image = correctFringing(image, amount: edits[.chromatic] == 0 ? 25 : edits[.chromatic])
        }
        image = try spatial.retouch(image, source: source, strokes: edits.retouches)
        let exposure = edits[.exposure] * 0.05
        if exposure != 0 { image = filter("CIExposureAdjust", image, ["inputEV": exposure]) }
        let temperature = balanceTemperature(edits)
        if temperature != 0 || edits[.tint] != 0 {
            image = filter("CITemperatureAndTint", image, [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: 6500 + temperature * 30, y: edits[.tint] * 1.5)
            ])
        }
        if edits[.vibrance] != 0 {
            image = filter("CIVibrance", image, ["inputAmount": edits[.vibrance] / 100])
        }
        if edits.needsHDRCurveInput {
            image = applyExtendedCurves(image, edits: edits)
        }
        let pointColor = try edits.pointColor.sample.map { try spatial.sample(source, at: $0) }
        if let cube = try colorCube(edits, sample: pointColor) {
            let transform = CIFilter.colorCubeWithColorSpace()
            transform.inputImage = image
            transform.cubeDimension = 33
            transform.cubeData = cube
            transform.colorSpace = workingColor
            transform.extrapolate = preserveHighlights
            image = transform.outputImage ?? image
        }
        image = try effects(image, edits: edits, scale: scale)
        image = try spatial.applyMasks(image, source: source, depth: depth, masks: edits.masks)
        if edits.lens.enabled || showDepth {
            image = try spatial.lensBlur(image, source: source, depth: depth,
                                         settings: edits.lens, scale: scale, showDepth: showDepth)
        }
        if let overlayMask {
            image = try spatial.highlightMask(overlayMask, over: image, source: source, depth: depth)
        }
        return crop(image.cropped(to: bounds), settings: edits.crop)
    }

    func limitHDR(_ image: CIImage, limit: HDRLimit) -> CIImage {
        guard let headroom = limit.headroom else { return image }
        return hdrLimitKernel?.apply(extent: image.extent, arguments: [image, headroom]) ?? image
    }

    func prepareSDR(_ image: CIImage, edits: PhotoAdjustments, scale: Double) -> CIImage {
        let toneMap = edits.hdrLimit != .off
        guard toneMap || edits.hasSDRSettings else { return image }
        let tone = CIVector(x: edits[sdr: .brightness] / 60, y: edits[sdr: .contrast] / 150,
                            z: edits[sdr: .highlights] / 100, w: edits[sdr: .shadows] / 100)
        let whites = edits[sdr: .whites] / 100
        let saturation = edits[sdr: .highlightSaturation] / 100
        var result = sdrToneKernel?.apply(extent: image.extent, arguments: [
            image, tone, whites, saturation, toneMap ? 1.0 : 0.0
        ]) ?? image
        let clarity = edits[sdr: .clarity]
        if clarity != 0 {
            result = detail(result, radius: max(1, 24 * scale), amount: clarity / 120)
        }
        return result
    }

    private func balanceTemperature(_ edits: PhotoAdjustments) -> Double {
        let preset: Double = switch edits.whiteBalance {
        case .original, .auto: 0
        case .daylight: 8
        case .cloudy: 22
        case .tungsten: -35
        }
        return preset + edits[.temperature]
    }

    private func effects(_ source: CIImage, edits: PhotoAdjustments, scale: Double) throws -> CIImage {
        try Task.checkCancellation()
        let bounds = source.extent
        var image = source
        if edits[.texture] != 0 {
            image = detail(image, radius: max(0.45, 2.0 * scale), amount: edits[.texture] / 110)
        }
        if edits[.clarity] != 0 {
            image = detail(image, radius: max(1, 24 * scale), amount: edits[.clarity] / 120)
        }
        if edits[.vignette] != 0 {
            image = filter("CIVignette", image, [
                "inputIntensity": edits[.vignette] / 65, "inputRadius": max(bounds.width, bounds.height) / 650
            ])
        }
        if edits[.glow] > 0 {
            image = filter("CIBloom", image.clampedToExtent(), [
                "inputIntensity": edits[.glow] / 125, "inputRadius": max(1, 14 * scale)
            ]).cropped(to: bounds)
        }
        if edits[.grain] > 0 {
            let noise = CIFilter(name: "CIRandomGenerator")?.outputImage
            if let noise {
                // 颗粒按坐标确定，重复渲染不会因随机种子不同而闪烁。
                let gray = filter("CIColorControls", noise.cropped(to: bounds), ["inputSaturation": 0])
                image = detailKernel?.apply(extent: bounds, arguments: [image, gray, CGFloat(edits[.grain] / 600), 1]) ?? image
            }
        }
        if edits[.noise] > 0 {
            image = filter("CINoiseReduction", image, ["inputNoiseLevel": edits[.noise] / 700, "inputSharpness": 0.4])
        }
        if edits[.colorNoise] > 0 {
            let smooth = filter("CIGaussianBlur", image.clampedToExtent(), ["inputRadius": max(0.6, 3.0 * scale)]).cropped(to: bounds)
            image = chromaKernel?.apply(extent: bounds, arguments: [image, smooth, CGFloat(edits[.colorNoise] / 100)]) ?? image
        }
        if edits[.sharpness] > 0 {
            image = filter("CISharpenLuminance", image, ["inputSharpness": edits[.sharpness] / 65])
        }
        return image.cropped(to: bounds)
    }

    private func detail(_ image: CIImage, radius: Double, amount: Double) -> CIImage {
        let blurred = filter("CIGaussianBlur", image.clampedToExtent(), ["inputRadius": radius]).cropped(to: image.extent)
        return detailKernel?.apply(extent: image.extent, arguments: [image, blurred, CGFloat(amount), 0]) ?? image
    }

    private func correctFringing(_ image: CIImage, amount: Double) -> CIImage {
        let ratio = min(0.008, max(-0.008, amount / 12_500))
        let center = CGPoint(x: image.extent.midX, y: image.extent.midY)
        func scaled(_ scale: CGFloat) -> CIImage {
            let matrix = CGAffineTransform(translationX: center.x, y: center.y)
                .scaledBy(x: scale, y: scale).translatedBy(x: -center.x, y: -center.y)
            return image.clampedToExtent().transformed(by: matrix).cropped(to: image.extent)
        }
        return fringeKernel?.apply(extent: image.extent, arguments: [scaled(1 + ratio), image, scaled(1 - ratio)]) ?? image
    }

    private func crop(_ image: CIImage, settings: PhotoCrop) -> CIImage {
        let oriented = image.oriented([CGImagePropertyOrientation.up, .right, .down, .left][(settings.turns % 4 + 4) % 4])
        let flipped = settings.mirrored ? oriented.oriented(.upMirrored) : oriented
        let rotated = straighten(flipped, angle: settings.angle)
        let bounds = rotated.extent
        let x = min(max(0, settings.x), 0.99), y = min(max(0, settings.y), 0.99)
        let w = min(1 - x, max(0.01, settings.width)), h = min(1 - y, max(0.01, settings.height))
        let rect = CGRect(x: bounds.minX + x * bounds.width, y: bounds.maxY - (y + h) * bounds.height,
                          width: w * bounds.width, height: h * bounds.height).integral.intersection(bounds)
        return rotated.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
    }

    private func straighten(_ image: CIImage, angle: Double) -> CIImage {
        let bounds = image.extent
        guard angle.isFinite, angle != 0, !bounds.isEmpty else { return image }
        let radians = -min(20, max(-20, angle)) * .pi / 180
        let aspect = max(bounds.width / bounds.height, bounds.height / bounds.width)
        // 绕中心旋转并放大到覆盖原画幅，避免裁剪边缘出现空白。
        let scale = cos(radians) + abs(sin(radians)) * aspect
        let transform = CGAffineTransform(translationX: bounds.midX, y: bounds.midY)
            .rotated(by: radians).scaledBy(x: scale, y: scale)
            .translatedBy(x: -bounds.midX, y: -bounds.midY)
        return image.clampedToExtent().transformed(by: transform).cropped(to: bounds)
    }

    private struct ColorSignature: Equatable {
        let global: [String: Double]
        let profile: PhotoProfile
        let bw: Bool
        let hdr: Bool
        let preset: StudioPreset?
        let amount: Double
        let curves: [String: [PhotoPoint]]
        let mixer: [Int: ColorMix]
        let pointMix: ColorMix
        let pointRange: Double
        let sample: SIMD3<Double>?
        let grading: ColorGrading
    }

    private func applyExtendedCurves(_ image: CIImage, edits: PhotoAdjustments) -> CIImage {
        let count = 2048
        let headroom = ToneCurve.hdrHeadroom
        let combined = edits.curves[ToneCurve.sdrHDRKey].map { ToneCurve.samples($0, count: count) }
        var legacy: [CurveChannel: [Double]] = [:]
        if edits.usesLegacyHDRChannels {
            for channel in CurveChannel.allCases {
                if let points = edits.curves[edits.curveKey(for: channel)] {
                    legacy[channel] = ToneCurve.samples(points, count: count)
                }
            }
        }
        guard combined != nil || !legacy.isEmpty else { return image }
        var table = [Float]()
        table.reserveCapacity(count * 3)
        // Core Image 的查找表以线性光取样。先换算到图表坐标，再把曲线输出转回线性光。
        for index in 0..<count {
            let value = legacy[.rgb]?[index] ?? Double(index) / Double(count - 1)
            for channel in [CurveChannel.red, .green, .blue] {
                let linear = (legacy[channel].map { lookup(value, $0) } ?? value) * headroom
                let output: Double
                if let combined {
                    let position = ToneCurve.sdrHDRPosition(forLinearValue: linear)
                    output = ToneCurve.linearValue(atSDRHDRPosition: lookup(position, combined))
                } else {
                    output = linear
                }
                table.append(Float(output))
            }
        }
        let filter = CIFilter.colorCurves()
        filter.inputImage = image
        filter.curvesData = table.withUnsafeBytes { Data($0) }
        filter.curvesDomain = CIVector(x: 0, y: headroom)
        filter.colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        return filter.outputImage ?? image
    }

    private func colorCube(_ edits: PhotoAdjustments, sample: SIMD3<Double>?) throws -> Data? {
        let keys: [PhotoControl] = [.contrast, .midtones, .highlights, .shadows, .whites, .blacks, .saturation, .dehaze]
        // 旧版 HDR 通道已经在浮点阶段处理，旧亮度曲线继续参与渲染。
        let curveKeys = edits.usesLegacyHDRChannels ? ["luminance"] : CurveChannel.allCases.map(\.rawValue) + ["luminance"]
        let points = edits.curves.filter { curveKeys.contains($0.key) }
        let active = keys.contains { edits[$0] != 0 } || edits.profile != .color || edits.blackWhite ||
            edits.highlightCompression || edits.preset != nil || !points.isEmpty ||
            !edits.mixer.isEmpty || sample != nil || edits.grading != ColorGrading()
        guard active else { return nil }
        let signature = ColorSignature(global: Dictionary(uniqueKeysWithValues: keys.map { ($0.rawValue, edits[$0]) }),
            profile: edits.profile, bw: edits.blackWhite, hdr: edits.highlightCompression, preset: edits.preset, amount: edits.presetAmount,
            curves: points, mixer: edits.mixer, pointMix: edits.pointColor.mix, pointRange: edits.pointColor.range,
            sample: sample, grading: edits.grading)
        if signature == lastColor { return lastCube }
        let hasGrading = edits.grading != ColorGrading()
        let curves = points.mapValues { ToneCurve.samples($0, count: 2049) }
        var table: [Float] = []
        table.reserveCapacity(33 * 33 * 33 * 4)
        for b in 0...32 {
            try Task.checkCancellation()
            for g in 0...32 {
                for r in 0...32 {
                    let result = mapColor(SIMD3(Double(r), Double(g), Double(b)) / 32, edits, curves, sample, hasGrading: hasGrading)
                    table.append(Float(clamp(result.x))); table.append(Float(clamp(result.y)))
                    table.append(Float(clamp(result.z))); table.append(1)
                }
            }
        }
        let cube = table.withUnsafeBytes { Data($0) }
        lastColor = signature
        lastCube = cube
        return cube
    }

    private func mapColor(_ color: SIMD3<Double>, _ e: PhotoAdjustments,
                          _ curves: [String: [Double]], _ sample: SIMD3<Double>?, hasGrading: Bool) -> SIMD3<Double> {
        let y = luma(color)
        let contrast = 1 + e[.contrast] / 130 + e[.dehaze] / 200 + (e.profile == .vivid ? 0.1 : (e.profile == .neutral ? -0.09 : 0))
        let bright = e[.highlights] / 250 * pow(y, 2) + e[.whites] / 350 * pow(y, 5)
        let dark = e[.shadows] / 250 * pow(1 - y, 2) + e[.blacks] / 350 * pow(1 - y, 5)
        // 中间调的权重在纯黑、纯白处降为零，峰值位于中灰。
        let midtones = e[.midtones] / 150 * y * (1 - y)
        var c = (color - 0.5) * contrast + 0.5 + bright + dark + midtones - e[.dehaze] / 900
        if e.highlightCompression { c -= 0.16 * pow(y, 3) }
        let saturation = 1 + e[.saturation] / 100 + (e.profile == .vivid ? 0.14 : 0)
        c = SIMD3(repeating: luma(c)) + (c - luma(c)) * saturation
        if let preset = e.preset { c += (presetColor(preset, c) - c) * (e.presetAmount / 100) }
        if !e.mixer.isEmpty || sample != nil { c = mixColors(c, e, sample) }
        if hasGrading { c = grade(c, e.grading) }
        if e.blackWhite || e.profile == .monochrome { c = SIMD3(repeating: luma(c)) }
        if let combined = curves["rgb"] { c = map(c, combined) }
        if let red = curves["red"] { c.x = lookup(c.x, red) }
        if let green = curves["green"] { c.y = lookup(c.y, green) }
        if let blue = curves["blue"] { c.z = lookup(c.z, blue) }
        if let luminosity = curves["luminance"] { let value = luma(c); c += lookup(value, luminosity) - value }
        return c
    }

    private func mixColors(_ color: SIMD3<Double>, _ edits: PhotoAdjustments, _ sample: SIMD3<Double>?) -> SIMD3<Double> {
        var hsv = rgbToHSV(color)
        let centers = [0.0, 0.083, 0.167, 0.333, 0.5, 0.62, 0.75, 0.88]
        for (index, center) in centers.enumerated() {
            if let mix = edits.mixer[index] {
                let distance = hueDistance(hsv.x, center)
                let weight = smoothstep(1 - distance / 0.15) * min(1, hsv.y * 5)
                hsv = adjusted(hsv, mix, weight)
            }
        }
        if let sample {
            let point = rgbToHSV(sample)
            let tolerance = max(0.02, edits.pointColor.range / 180)
            let distance = hueDistance(hsv.x, point.x) + abs(hsv.y - point.y) * 0.25 + abs(hsv.z - point.z) * 0.15
            hsv = adjusted(hsv, edits.pointColor.mix, smoothstep(1 - distance / tolerance))
        }
        return hsvToRGB(hsv)
    }

    private func adjusted(_ hsv: SIMD3<Double>, _ mix: ColorMix, _ weight: Double) -> SIMD3<Double> {
        SIMD3(wrap(hsv.x + mix.hue / 360 * weight),
              clamp(hsv.y * (1 + mix.saturation / 100 * weight)), clamp(hsv.z + mix.luminance / 220 * weight))
    }

    private func grade(_ color: SIMD3<Double>, _ grading: ColorGrading) -> SIMD3<Double> {
        let position = clamp(luma(color) - grading.balance / 300)
        let spread = 1.7 - grading.blending / 100
        let weights = [pow(1 - position, spread * 2), max(0, 1 - abs(position - 0.5) * 2), pow(position, spread * 2), 1]
        var result = color
        for (wheel, weight) in zip([grading.shadows, grading.midtones, grading.highlights, grading.global], weights) {
            if wheel.saturation == 0 && wheel.luminance == 0 { continue }
            let tint = hsvToRGB(SIMD3(wheel.hue, 1, 1))
            result += (tint - luma(tint)) * (wheel.saturation / 100 * 0.36 * weight)
            result += wheel.luminance / 220 * weight
        }
        return result
    }

    private func presetColor(_ preset: StudioPreset, _ c: SIMD3<Double>) -> SIMD3<Double> {
        let y = luma(c)
        switch preset {
        case .clean: return (c - 0.5) * 1.06 + 0.52
        case .monochrome: return SIMD3(repeating: (y - 0.5) * 1.16 + 0.51)
        case .vintage: return c * SIMD3(1.05, 0.95, 0.81) + SIMD3(0.07, 0.055, 0.045)
        case .travel: return y + (c - y) * 1.24 + SIMD3(0.025, 0.01, -0.009)
        case .lifestyle: return c * SIMD3(1.05, 1.0, 0.91) + 0.025
        case .cool: return c * SIMD3(0.91, 0.98, 1.09) + SIMD3(0.0, 0.015, 0.025)
        case .matte: return c * 0.87 + 0.075
        case .vivid: return (y + (c - y) * 1.37 - 0.5) * 1.10 + 0.5
        }
    }

    private func lookup(_ input: Double, _ values: [Double]) -> Double {
        let position = clamp(input) * Double(values.count - 1), index = Int(position)
        if index == values.count - 1 { return values[index] }
        return values[index] + (values[index + 1] - values[index]) * (position - Double(index))
    }
    private func map(_ c: SIMD3<Double>, _ values: [Double]) -> SIMD3<Double> {
        SIMD3(lookup(c.x, values), lookup(c.y, values), lookup(c.z, values))
    }

    private let hdrLimitKernel = PhotoKernel.hdrLimit.loadIfAvailable()
    private let sdrToneKernel = PhotoKernel.sdrTone.loadIfAvailable()
    private let detailKernel = PhotoKernel.detail.loadIfAvailable()
    private let chromaKernel = PhotoKernel.chroma.loadIfAvailable()
    private let fringeKernel = PhotoKernel.fringe.loadIfAvailable()
}

func clamp(_ value: Double) -> Double { min(1, max(0, value)) }
func smoothstep(_ x: Double) -> Double { let t = clamp(x); return t * t * (3 - 2 * t) }
func wrap(_ value: Double) -> Double { value - floor(value) }
func hueDistance(_ a: Double, _ b: Double) -> Double { let d = abs(a - b); return min(d, 1 - d) }
func luma(_ rgb: SIMD3<Double>) -> Double { 0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z }
func rgbToHSV(_ rgb: SIMD3<Double>) -> SIMD3<Double> {
    let r = clamp(rgb.x), g = clamp(rgb.y), b = clamp(rgb.z)
    let top = max(r, g, b), low = min(r, g, b), d = top - low
    guard d > 0.000001 else { return SIMD3(0, 0, top) }
    let turn = top == r ? (g - b) / d : (top == g ? (b - r) / d + 2 : (r - g) / d + 4)
    return SIMD3(wrap(turn / 6), top > 0 ? d / top : 0, top)
}
func hsvToRGB(_ hsv: SIMD3<Double>) -> SIMD3<Double> {
    let h = wrap(hsv.x) * 6
    let c = hsv.z * hsv.y, x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)), m = hsv.z - c
    switch Int(h) {
    case 0: return SIMD3(c + m, x + m, m)
    case 1: return SIMD3(x + m, c + m, m)
    case 2: return SIMD3(m, c + m, x + m)
    case 3: return SIMD3(m, x + m, c + m)
    case 4: return SIMD3(x + m, m, c + m)
    default: return SIMD3(c + m, m, x + m)
    }
}
func filter(_ name: String, _ image: CIImage, _ values: [String: Any]) -> CIImage {
    guard let filter = CIFilter(name: name) else { return image }
    filter.setValue(image, forKey: kCIInputImageKey)
    for (key, value) in values where filter.inputKeys.contains(key) {
        filter.setValue(value, forKey: key)
    }
    return filter.outputImage ?? image
}
