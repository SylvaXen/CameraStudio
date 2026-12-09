import Foundation
import ImageIO
import SharedContracts

/// ImageIO 桥接集中在此模块，领域模型不暴露非 Sendable 的 Any 字典。
public enum ImageMetadata {
    public static func read(at url: URL) throws -> PhotoMetadata {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        else { throw StudioError.invalidImage }
        var basic: [MetadataField] = []
        var sections: [MetadataSection] = []
        if let format = CGImageSourceGetType(source) { basic.append(field("格式", value: format as String)) }
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            basic.append(field("文件大小", value: ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)))
        }
        for key in properties.keys.sorted() {
            if let dictionary = properties[key] as? [String: Any] {
                sections.append(MetadataSection(name: groupName(key), fields: flatten(dictionary)))
            } else if let value = properties[key] {
                basic.append(field(key, value: display(value)))
            }
        }
        return PhotoMetadata(sections: [MetadataSection(name: "文件", fields: basic)] + sections,
                             orientation: properties[kCGImagePropertyOrientation as String] as? Int)
    }

    /// 从原图按需读取横幅字段。坐标、序列号等隐私数据不会进入画面。
    public static func captureBannerLines(source url: URL, options: CaptureBannerOptions) -> [String] {
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        let original = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [String: Any] } ?? [:]
        let exif = original[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let tiff = original[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        let auxiliary = original[kCGImagePropertyExifAuxDictionary as String] as? [String: Any] ?? [:]

        func clean(_ value: Any?) -> String? {
            guard let value = value as? String else { return nil }
            let text = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return text.isEmpty ? nil : String(text.prefix(160))
        }
        func number(_ key: CFString) -> Double? {
            guard let value = (exif[key as String] as? NSNumber)?.doubleValue, value.isFinite, value > 0 else { return nil }
            return value
        }
        func decimal(_ value: Double) -> String {
            value.formatted(.number.grouping(.never).precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US_POSIX")))
        }
        let make = clean(tiff[kCGImagePropertyTIFFMake as String])
        let model = clean(tiff[kCGImagePropertyTIFFModel as String])
        let camera = [make.flatMap { name in model?.lowercased().hasPrefix(name.lowercased()) == true ? nil : name }, model]
            .compactMap { $0 }.joined(separator: " ")
        let lens = clean(exif[kCGImagePropertyExifLensModel as String]) ?? clean(auxiliary[kCGImagePropertyExifAuxLensModel as String])

        let focal = number(kCGImagePropertyExifFocalLength).map { decimal($0) + " mm" }
        let aperture = number(kCGImagePropertyExifFNumber).map { "f/" + decimal($0) }
        let shutter = number(kCGImagePropertyExifExposureTime).map { seconds in
            seconds <= 0.5 ? "1/" + decimal(min(1_000_000, (1 / seconds).rounded())) + " s" : decimal(seconds) + " s"
        }
        let isoValue = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.doubleValue
            ?? number(kCGImagePropertyExifISOSpeed)
        let iso = isoValue.flatMap { $0.isFinite && $0 > 0 ? "ISO " + decimal($0) : nil }
        let exposure = [focal, aperture, shutter, iso].compactMap { $0 }.joined(separator: "   ·   ")
        let date = clean(exif[kCGImagePropertyExifDateTimeOriginal as String])
        let dateLabel = date.map {
            String($0.prefix(10)).replacingOccurrences(of: ":", with: "-") + String($0.dropFirst(10))
        }
        let equipment = [options.showsCamera ? camera : nil, options.showsLens ? lens : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "   ·   ")
        return [clean(options.title), equipment, options.showsExposure ? exposure : nil, options.showsDate ? dateLabel : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }
    }

    /// 拷贝适合重新编码的标准字段，重写像素结构信息。
    /// 不复制 MakerNote、缩略图、TIFF 数据偏移等依赖原文件布局的字段。
    public static func exportProperties(source url: URL, policy: ExportMetadataPolicy,
                                        width: Int, height: Int) -> [String: Any] {
        var result: [String: Any] = [:]
        if policy != .strip, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let original = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] {
            var exif = original[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
            for key in ["MakerNote", "SubjectArea", "SubjectLocation", "RelatedSoundFile"] { exif[key] = nil }
            // 像素已经按 EXIF 方向旋转，不能沿用原图的宽高与色彩空间声明。
            exif[kCGImagePropertyExifPixelXDimension as String] = width
            exif[kCGImagePropertyExifPixelYDimension as String] = height
            exif[kCGImagePropertyExifColorSpace as String] = 1
            result[kCGImagePropertyExifDictionary as String] = exif
            let tiff = original[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
            let allowed = ["Make", "Model", "Artist", "Copyright", "ImageDescription", "DateTime", "DocumentName"]
            var outputTIFF = tiff.filter { allowed.contains($0.key) }
            outputTIFF[kCGImagePropertyTIFFSoftware as String] = "CameraStudio"
            outputTIFF[kCGImagePropertyTIFFOrientation as String] = 1
            result[kCGImagePropertyTIFFDictionary as String] = outputTIFF
            // 辅助 EXIF 包含镜头型号、序列号等；标准 IPTC 保留标题、作者和版权。
            for key in [kCGImagePropertyExifAuxDictionary, kCGImagePropertyIPTCDictionary] {
                if let dictionary = original[key as String] { result[key as String] = dictionary }
            }
            if policy == .preserve {
                result[kCGImagePropertyGPSDictionary as String] = original[kCGImagePropertyGPSDictionary as String]
            }
        }
        result[kCGImagePropertyOrientation as String] = 1
        result[kCGImagePropertyPixelWidth as String] = width
        result[kCGImagePropertyPixelHeight as String] = height
        return result
    }

    private static func flatten(_ dictionary: [String: Any], prefix: String = "") -> [MetadataField] {
        dictionary.keys.sorted().flatMap { key -> [MetadataField] in
            guard let value = dictionary[key] else { return [] }
            let path = prefix.isEmpty ? key : prefix + "." + key
            if let nested = value as? [String: Any] { return flatten(nested, prefix: path) }
            return [MetadataField(key: path, title: labels[key] ?? path, value: formatted(key: key, value: value))]
        }
    }
    private static func field(_ key: String, value: String) -> MetadataField {
        MetadataField(key: key, title: labels[key] ?? key, value: value)
    }
    private static func display(_ value: Any) -> String {
        if let data = value as? Data { return "二进制数据（\(data.count) 字节）" }
        if let array = value as? [Any] { return array.map(display).joined(separator: ", ") }
        if let number = value as? NSNumber { return number.stringValue }
        return String(describing: value)
    }
    private static func formatted(key: String, value: Any) -> String {
        guard let number = value as? NSNumber else { return display(value) }
        let amount = number.doubleValue
        switch key {
        case "ExposureTime":
            guard amount > 0, amount.isFinite else { return display(value) }
            let denominator = 1 / amount
            // 0.8 秒等非标准分数不能四舍五入显示成 1/1 秒。
            if amount < 1, abs(denominator - denominator.rounded()) < 0.001 {
                return String(format: "1/%.0f 秒", denominator)
            }
            return "\(number) 秒"
        case "FNumber": return "f/\(number)"
        case "FocalLength", "FocalLenIn35mmFilm": return "\(number) mm"
        case "ExposureBiasValue": return "\(number) EV"
        case "Altitude": return "\(number) m"
        case "Flash":
            return "\(number)（\((number.intValue & 1) != 0 ? "已闪光" : "未闪光")）"
        default: return display(value)
        }
    }
    private static func groupName(_ name: String) -> String {
        switch name {
        case "{Exif}": "EXIF 拍摄参数"
        case "{TIFF}": "TIFF 相机与版权"
        case "{GPS}": "GPS 定位"
        case "{IPTC}": "IPTC 内容与版权"
        case "{ExifAux}": "EXIF 镜头与辅助信息"
        default: name.trimmingCharacters(in: CharacterSet(charactersIn: "{}"))
        }
    }
    private static let labels: [String: String] = [
        "Make": "相机厂商", "Model": "相机型号", "LensMake": "镜头厂商", "LensModel": "镜头型号",
        "LensSpecification": "镜头规格", "LensInfo": "镜头规格", "LensSerialNumber": "镜头序列号",
        "CameraOwnerName": "相机所有者", "BodySerialNumber": "机身序列号", "SerialNumber": "序列号", "OwnerName": "所有者",
        "DateTimeOriginal": "拍摄时间", "DateTimeDigitized": "数字化时间", "DateTime": "修改时间",
        "OffsetTimeOriginal": "拍摄时区偏移", "OffsetTimeDigitized": "数字化时区偏移", "OffsetTime": "时区偏移",
        "SubsecTimeOriginal": "拍摄亚秒", "ExposureTime": "快门时间", "FNumber": "光圈",
        "ISOSpeedRatings": "ISO", "PhotographicSensitivity": "ISO", "ExposureBiasValue": "曝光补偿",
        "FocalLength": "焦距", "FocalLenIn35mmFilm": "等效 35mm 焦距", "Flash": "闪光灯",
        "WhiteBalance": "白平衡模式", "MeteringMode": "测光模式", "ExposureProgram": "曝光程序",
        "ExposureMode": "曝光模式", "ColorSpace": "色彩空间代码", "ProfileName": "色彩配置",
        "PixelWidth": "像素宽度", "PixelHeight": "像素高度", "PixelXDimension": "EXIF 像素宽度",
        "PixelYDimension": "EXIF 像素高度", "Orientation": "方向代码", "Depth": "位深",
        "Latitude": "纬度", "LatitudeRef": "南北纬", "Longitude": "经度", "LongitudeRef": "东西经",
        "Altitude": "海拔", "AltitudeRef": "海拔基准", "TimeStamp": "GPS UTC 时间", "DateStamp": "GPS 日期",
        "Artist": "作者", "Copyright": "版权", "ImageDescription": "图像描述", "Software": "处理软件",
        "Caption/Abstract": "说明", "Keywords": "关键词", "ObjectName": "标题", "Byline": "作者"
    ]
}
