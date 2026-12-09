import Foundation

public enum PhotoControl: String, CaseIterable, Sendable {
    case exposure, contrast, midtones, highlights, shadows, whites, blacks
    case temperature, tint, vibrance, saturation
    case texture, clarity, dehaze, vignette, grain, glow
    case sharpness, noise, colorNoise, chromatic, distortion

    public var range: ClosedRange<Double> {
        switch self {
        case .grain, .glow, .sharpness, .noise, .colorNoise, .chromatic: 0...100
        default: -100...100
        }
    }
}

public enum PortraitControl: String, CaseIterable, Sendable {
    case smoothing, skinLight, warmth, redness, shine
    case underEye, eyeLight, eyeDetail, teeth, lipColor
}

/// 图像坐标采用左上原点，位置与尺寸归一化，预览和导出采用同一参数。
public struct PhotoPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

public enum CurveChannel: String, CaseIterable, Codable, Sendable { case rgb, red, green, blue }
public enum HDRLimit: Int, CaseIterable, Codable, Sendable {
    case off = 0
    case full = -1
    case oneStop = 1, twoStops, threeStops, fourStops

    public var headroom: Double? { rawValue > 0 ? exp2(Double(rawValue)) : nil }
}

public enum SDRControl: String, CaseIterable, Sendable {
    case brightness, contrast, clarity, highlights, shadows, whites, highlightSaturation
}

public enum PhotoProfile: String, CaseIterable, Codable, Sendable { case color, neutral, vivid, monochrome }
public enum WhiteBalance: String, CaseIterable, Codable, Sendable { case original, auto, daylight, cloudy, tungsten }
public enum StudioPreset: String, CaseIterable, Codable, Sendable {
    case clean, monochrome, vintage, travel, lifestyle, cool, matte, vivid
}
public enum BokehShape: String, CaseIterable, Codable, Sendable { case circle, soft, polygon, ring, oval }
public enum RetouchMode: String, CaseIterable, Codable, Sendable { case remove, heal, clone }
public enum MaskKind: String, CaseIterable, Codable, Sendable {
    case subject, sky, background, landscape, object, brush, linear, radial, color, luminance, depth, people
}

public struct ColorMix: Codable, Equatable, Sendable {
    public var hue = 0.0
    public var saturation = 0.0
    public var luminance = 0.0
    public init() {}
}

public struct ColorWheel: Codable, Equatable, Sendable {
    public var hue = 0.0
    public var saturation = 0.0
    public var luminance = 0.0
    public init() {}
}

public struct ColorGrading: Codable, Equatable, Sendable {
    public var shadows = ColorWheel()
    public var midtones = ColorWheel()
    public var highlights = ColorWheel()
    public var global = ColorWheel()
    public var blending = 50.0
    public var balance = 0.0
    public init() {}
}

public struct PointColor: Codable, Equatable, Sendable {
    public var sample: PhotoPoint?
    public var range = 35.0
    public var mix = ColorMix()
    public init() {}
}

public struct PhotoStroke: Codable, Equatable, Sendable {
    public var points: [PhotoPoint]
    public var size: Double
    public var feather: Double
    public var flow: Double
    public var subtract: Bool
    public init(points: [PhotoPoint], size: Double, feather: Double = 50, flow: Double = 100, subtract: Bool = false) {
        self.points = points
        self.size = size
        self.feather = feather
        self.flow = flow
        self.subtract = subtract
    }
}

public struct RetouchStroke: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var mode: RetouchMode
    public var stroke: PhotoStroke
    public var source: PhotoPoint?
    public var detectObject: Bool
    public var personOnly: Bool?
    public init(mode: RetouchMode, stroke: PhotoStroke, source: PhotoPoint? = nil, detectObject: Bool = false, personOnly: Bool = false) {
        self.mode = mode
        self.stroke = stroke
        self.source = source
        self.detectObject = detectObject
        self.personOnly = personOnly ? true : nil
    }
}

public struct PhotoMask: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var kind: MaskKind
    public var start: PhotoPoint?
    public var end: PhotoPoint?
    public var strokes: [PhotoStroke] = []
    public var low = 20.0
    public var high = 80.0
    public var exposure = 0.0
    public var contrast = 0.0
    public var saturation = 0.0
    public var inverted = false
    public init(kind: MaskKind) { self.kind = kind }
}

public struct LensEffect: Codable, Equatable, Sendable {
    public var enabled = false
    public var amount = 50.0
    public var shape = BokehShape.circle
    public var catEye = 0.0
    public var boost = 50.0
    public var start = 15.0
    public var end = 65.0
    public var focus: PhotoPoint?
    public var refinements: [PhotoStroke] = []
    public var automaticMask: Bool?
    public init() {}
}

public struct PhotoCrop: Codable, Equatable, Sendable {
    public var x = 0.0
    public var y = 0.0
    public var width = 1.0
    public var height = 1.0
    public var turns = 0
    public var mirrored = false
    private var savedAngle: Double?
    public var angle: Double {
        get { savedAngle ?? 0 }
        set { savedAngle = newValue == 0 || !newValue.isFinite ? nil : min(20, max(-20, newValue)) }
    }
    public init() {}
}

public struct PhotoAdjustments: Codable, Equatable, Sendable {
    public var values: [String: Double] = [:]
    public var profile = PhotoProfile.color
    public var whiteBalance = WhiteBalance.original
    public var blackWhite = false
    public var highlightCompression = false
    public var preset: StudioPreset?
    public var presetAmount = 100.0
    public var curves: [String: [PhotoPoint]] = [:]
    // 旧版已启用的 HDR 通道曲线仍按原来的坐标渲染和编辑。
    private var savedCurveMode: String?
    public var usesLegacyHDRChannels: Bool { savedCurveMode == "HDR" }
    public var needsHDRCurveInput: Bool { usesLegacyHDRChannels || curves[ToneCurve.sdrHDRKey] != nil }

    public func curveKey(for channel: CurveChannel) -> String {
        usesLegacyHDRChannels ? "hdr." + channel.rawValue : channel.rawValue
    }
    public var mixer: [Int: ColorMix] = [:]
    public var pointColor = PointColor()
    public var grading = ColorGrading()
    public var lens = LensEffect()
    public var chromaticCorrection = false
    public var lensCorrection = false
    public var crop = PhotoCrop()
    public var retouches: [RetouchStroke] = []
    public var masks: [PhotoMask] = []
    // 可选存储让已有照片和版本继续使用原来的显示与导出参数。
    private var savedHDRLimit: HDRLimit?
    private var sdrValues: [String: Double]?
    public var hdrLimit: HDRLimit {
        get { savedHDRLimit ?? .off }
        set { savedHDRLimit = newValue == .off ? nil : newValue }
    }
    public var hasSDRSettings: Bool { sdrValues != nil }
    public init() {}

    public subscript(control: PhotoControl) -> Double {
        get { values[control.rawValue] ?? 0 }
        set { values[control.rawValue] = newValue == 0 ? nil : newValue }
    }

    // 沿用可扩展的调整字典，旧配方缺少人像键时自然回到零。
    public subscript(portrait control: PortraitControl) -> Double {
        get { values["portrait." + control.rawValue] ?? 0 }
        set { values["portrait." + control.rawValue] = newValue == 0 ? nil : newValue }
    }

    public var hasPortraitAdjustments: Bool {
        PortraitControl.allCases.contains { self[portrait: $0] != 0 }
    }

    public subscript(sdr control: SDRControl) -> Double {
        get { sdrValues?[control.rawValue] ?? 0 }
        set {
            var values = sdrValues ?? [:]
            values[control.rawValue] = newValue == 0 ? nil : newValue
            sdrValues = values.isEmpty ? nil : values
        }
    }
}

public struct PhotoVersion: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var createdAt = Date()
    public var edits: PhotoAdjustments
    public init(edits: PhotoAdjustments) { self.edits = edits }
}

public struct PhotoAdjustmentRecord: Codable, Equatable, Sendable {
    public var revision: Int
    public var edits: PhotoAdjustments
    /// 继续读写旧项目的版本记录，以免后续保存调整时丢失历史数据。
    public var versions: [PhotoVersion]?
    public init(revision: Int = 0, edits: PhotoAdjustments = .init()) {
        self.revision = revision
        self.edits = edits
    }
}

public protocol PhotoAdjustmentRepository: Sendable {
    func loadAdjustments(for assetID: UUID) async throws -> PhotoAdjustmentRecord
    func saveAdjustments(_ record: PhotoAdjustmentRecord, for assetID: UUID) async throws
}
