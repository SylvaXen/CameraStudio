import Foundation

/// 语言选项只影响界面，配方和元数据的原始键值不参与翻译。
public enum StudioLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case english = "en"
    case japanese = "ja"

    public static let preferenceKey = "CameraStudio.language"
    public static var preference: Self {
        UserDefaults.standard.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .system
    }
    public var id: Self { self }
    public var name: String {
        switch self {
        case .system: text("跟随系统")
        case .simplifiedChinese: "简体中文"
        case .traditionalChinese: "繁體中文"
        case .english: "English"
        case .japanese: "日本語"
        }
    }

    public static func preferredLanguage(from identifiers: [String]) -> Self {
        for identifier in identifiers {
            let prefix = identifier.lowercased().replacingOccurrences(of: "_", with: "-")
            let code = prefix.split(separator: "-").first
            switch code {
            case "zh":
                let components = Set(prefix.split(separator: "-"))
                if components.contains("hans") { return .simplifiedChinese }
                if components.contains("hant") || !components.isDisjoint(with: ["tw", "hk", "mo"]) {
                    return .traditionalChinese
                }
                return .simplifiedChinese
            case "en": return .english
            case "ja": return .japanese
            default: continue
            }
        }
        return .english
    }

    private var resolved: Self {
        self == .system ? Self.preferredLanguage(from: Locale.preferredLanguages) : self
    }
    public var locale: Locale { Locale(identifier: resolved.rawValue) }

    public func text(_ key: String) -> String {
        switch resolved {
        case .english: return Self.catalog[key]?.english ?? key
        case .japanese: return Self.catalog[key]?.japanese ?? key
        case .traditionalChinese: return Self.traditional[key] ?? key
        case .system, .simplifiedChinese: return key
        }
    }
    public func format(_ key: String, _ values: String...) -> String {
        String(format: text(key), locale: locale, arguments: values.map { $0 as CVarArg })
    }

    /// 保留系统错误原文和用户文件名，仅翻译应用已知的错误消息及其参数。
    public func message(_ source: String) -> String {
        source.components(separatedBy: "\n").map { line in
            for prefix in ["配方保存失败：", "不支持的算法或版本：", "参数超出范围：", "暂不支持项目版本 "] where line.hasPrefix(prefix) {
                let detail = String(line.dropFirst(prefix.count))
                return text(prefix) + message(detail)
            }
            if let separator = line.firstIndex(of: "：") {
                let detail = String(line[line.index(after: separator)...])
                let translated = text(detail)
                if translated != detail { return String(line[...separator]) + translated }
            }
            return text(line)
        }.joined(separator: "\n")
    }

    /// 旧清单中的快门、闪光灯和二进制摘要仍可本地化，原始字段值保持可复制。
    public func metadataValue(_ value: String, key: String) -> String {
        if key == "ExposureTime", value.hasSuffix(" 秒") {
            return format("%@ 秒", String(value.dropLast(2)))
        }
        if key == "Flash" {
            for state in ["已闪光", "未闪光"] where value.hasSuffix("（" + state + "）") {
                return format("%@（%@）", String(value.dropLast(state.count + 2)), text(state))
            }
        }
        if value.hasPrefix("二进制数据（"), value.hasSuffix(" 字节）") {
            let count = String(value.dropFirst("二进制数据（".count).dropLast(" 字节）".count))
            return format("二进制数据（%@ 字节）", count)
        }
        return value
    }

    private struct Translation: Sendable {
        let english: String
        let japanese: String
    }
    private static let catalog: [String: Translation] = {
        guard let url = Bundle.module.url(forResource: "StudioTranslations", withExtension: "tsv"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var entries: [String: Translation] = [:]
        for line in source.split(separator: "\n") {
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard columns.count == 3 else { continue }
            entries[String(columns[0])] = Translation(english: String(columns[1]), japanese: String(columns[2]))
        }
        return entries
    }()
    private static let traditional: [String: String] = {
        // 先替换常用台湾摄影术语，再转换其余简体字，避免逐次渲染重复转换。
        let terms = [
            ("元数据", "中繼資料"), ("像素", "像素"), ("图像", "影像"), ("屏幕", "螢幕"),
            ("直方图", "色階分布圖"), ("胶片条", "底片欄"), ("文件", "檔案"), ("软件", "軟體"),
            ("图库", "圖庫"), ("导出", "匯出"), ("导入", "匯入"), ("保存", "儲存"),
            ("光学", "光學"), ("滤镜", "濾鏡"), ("剪裁", "裁切"), ("裁剪", "裁切")
        ]
        return Dictionary(uniqueKeysWithValues: catalog.keys.map { key in
            let regional = terms.reduce(key) { key, term in key.replacingOccurrences(of: term.0, with: term.1) }
            return (key, regional.applyingTransform(StringTransform("Simplified-Traditional"), reverse: false) ?? regional)
        })
    }()
}
