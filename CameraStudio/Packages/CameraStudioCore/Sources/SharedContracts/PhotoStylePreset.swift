import Foundation

/// 可移植的全局风格。裁剪、蒙版、修复、人像与输出设置仍由各照片保存。
public struct PhotoStylePreset: Codable, Equatable, Identifiable, Sendable {
    public static let toneControls: [PhotoControl] = [.exposure, .contrast, .midtones, .highlights, .shadows, .whites, .blacks]
    public static let colorControls: [PhotoControl] = [.temperature, .tint, .vibrance, .saturation]
    public static let detailControls: [PhotoControl] = [.texture, .clarity, .dehaze, .vignette, .grain, .glow, .sharpness, .noise, .colorNoise]
    public static let maximumNameLength = 80
    public static let maximumFileSize = 256 * 1024
    private static let controls = toneControls + colorControls + detailControls

    private struct Exchange: Codable {
        let format: String
        let version: Int
        let preset: PhotoStylePreset
    }

    public private(set) var id: UUID
    public private(set) var name: String
    public let baseStyle: StudioPreset?
    public let strength: Double
    public let profile: PhotoProfile
    public let whiteBalance: WhiteBalance
    public let blackWhite: Bool
    private let values: [String: Double]

    public init(id: UUID = UUID(), name: String, edits: PhotoAdjustments) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.baseStyle = edits.preset
        self.strength = edits.presetAmount
        self.profile = edits.profile
        self.whiteBalance = edits.whiteBalance
        self.blackWhite = edits.blackWhite
        self.values = Dictionary(uniqueKeysWithValues: Self.controls.compactMap { control in
            let value = edits[control]
            return value == 0 ? nil : (control.rawValue, value)
        })
    }

    public func apply(to edits: inout PhotoAdjustments) {
        edits.preset = baseStyle
        edits.presetAmount = strength
        edits.profile = profile
        edits.whiteBalance = whiteBalance
        edits.blackWhite = blackWhite
        for control in Self.controls { edits[control] = values[control.rawValue] ?? 0 }
    }

    public func withID(_ id: UUID) -> Self {
        var copy = self
        copy.id = id
        return copy
    }

    public func validated() throws -> Self {
        var copy = self
        copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !copy.name.isEmpty, copy.name.count <= Self.maximumNameLength else { throw StudioError.invalidPresetName }
        guard (0...100).contains(strength), values.allSatisfy({ key, value in
            guard let control = PhotoControl(rawValue: key), Self.controls.contains(control) else { return false }
            return control.range.contains(value)
        }) else { throw StudioError.invalidPreset }
        return copy
    }

    public func encodedFile() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(Exchange(format: "CameraStudio.Preset", version: 1, preset: validated()))
    }

    public static func decodeFile(_ data: Data) throws -> Self {
        guard data.count <= maximumFileSize,
              let exchange = try? JSONDecoder().decode(Exchange.self, from: data),
              exchange.format == "CameraStudio.Preset" else { throw StudioError.invalidPreset }
        guard exchange.version == 1 else { throw StudioError.unsupportedPresetVersion }
        return try exchange.preset.validated()
    }
}

public protocol PhotoStylePresetRepository: Sendable {
    func photoStylePresets() async throws -> [PhotoStylePreset]
    func savePhotoStylePresets(_ presets: [PhotoStylePreset], replacingExisting: Bool) async throws -> [PhotoStylePreset]
}
