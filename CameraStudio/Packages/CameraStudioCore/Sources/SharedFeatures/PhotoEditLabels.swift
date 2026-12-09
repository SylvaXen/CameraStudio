import SwiftUI
import SharedContracts

extension PortraitControl {
    var title: String {
        switch self {
        case .smoothing: "磨皮"
        case .skinLight: "肤色提亮"
        case .warmth: "肤色冷暖"
        case .redness: "减淡泛红"
        case .shine: "减弱油光"
        case .underEye: "淡化黑眼圈"
        case .eyeLight: "眼睛提亮"
        case .eyeDetail: "眼部清晰度"
        case .teeth: "牙齿去黄"
        case .lipColor: "唇色增强"
        }
    }
}

extension WorkbenchModel.Tool {
    var requiresPhoto: Bool { self != .info && self != .presets }

    var title: String {
        switch self {
        case .presets: "预设"
        case .edit: "编辑"
        case .crop: "裁剪"
        case .retouch: "修复"
        case .masks: "蒙版"
        case .info: "照片信息"
        }
    }
    var icon: String {
        switch self {
        case .presets: "square.stack"
        case .edit: "slider.horizontal.3"
        case .crop: "crop.rotate"
        case .retouch: "eraser"
        case .masks: "circle.dotted"
        case .info: "info.circle"
        }
    }
}

extension PhotoControl {
    var title: String {
        switch self {
        case .exposure: "曝光"
        case .contrast: "对比度"
        case .midtones: "中间调"
        case .highlights: "高光"
        case .shadows: "阴影"
        case .whites: "白色"
        case .blacks: "黑色"
        case .temperature: "色温"
        case .tint: "色调"
        case .vibrance: "自然饱和度"
        case .saturation: "饱和度"
        case .texture: "纹理"
        case .clarity: "清晰度"
        case .dehaze: "去除薄雾"
        case .vignette: "晕影"
        case .grain: "颗粒"
        case .glow: "辉光"
        case .sharpness: "锐化"
        case .noise: "噪点消除"
        case .colorNoise: "减少杂色"
        case .chromatic: "色差校正量"
        case .distortion: "手动畸变"
        }
    }
}

extension SDRControl {
    var title: String {
        switch self {
        case .brightness: "亮度"
        case .contrast: "对比度"
        case .clarity: "清晰度"
        case .highlights: "高光"
        case .shadows: "阴影"
        case .whites: "白场"
        case .highlightSaturation: "高光饱和度"
        }
    }
}

extension CurveChannel {
    var title: String {
        switch self {
        case .rgb: "RGB"
        case .red: "红色"
        case .green: "绿色"
        case .blue: "蓝色"
        }
    }
    var color: Color {
        switch self {
        case .rgb: .primary
        case .red: .red
        case .green: .green
        case .blue: .blue
        }
    }
}

extension PhotoProfile {
    var title: String {
        switch self {
        case .color: "颜色"
        case .neutral: "中性"
        case .vivid: "鲜艳"
        case .monochrome: "黑白"
        }
    }
}

extension WhiteBalance {
    var title: String {
        switch self {
        case .original: "原照设置"
        case .auto: "自动"
        case .daylight: "日光"
        case .cloudy: "阴天"
        case .tungsten: "钨丝灯"
        }
    }
}

extension StudioPreset {
    var title: String {
        switch self {
        case .clean: "通透"
        case .monochrome: "黑白"
        case .vintage: "复古"
        case .travel: "旅行"
        case .lifestyle: "生活方式"
        case .cool: "冷调"
        case .matte: "淡褪"
        case .vivid: "鲜艳"
        }
    }
}

extension BokehShape {
    var title: String {
        switch self {
        case .circle: "圆形"
        case .soft: "柔和"
        case .polygon: "多边形"
        case .ring: "环形"
        case .oval: "椭圆"
        }
    }
    var icon: String {
        switch self {
        case .circle: "circle.fill"
        case .soft: "circle.dotted"
        case .polygon: "hexagon.fill"
        case .ring: "circle.circle"
        case .oval: "oval.fill"
        }
    }
}

extension RetouchMode {
    var title: String {
        switch self {
        case .remove: "移除"
        case .heal: "修复"
        case .clone: "仿制"
        }
    }
}

extension MaskKind {
    var title: String {
        switch self {
        case .subject: "主体"
        case .sky: "天空"
        case .background: "背景"
        case .landscape: "风景"
        case .object: "对象"
        case .brush: "画笔"
        case .linear: "线性渐变"
        case .radial: "径向渐变"
        case .color: "颜色范围"
        case .luminance: "明亮度范围"
        case .depth: "深度范围"
        case .people: "人物"
        }
    }
    var icon: String {
        switch self {
        case .subject: "person.crop.circle.dashed"
        case .sky: "cloud.sun"
        case .background: "rectangle.dashed"
        case .landscape: "mountain.2"
        case .object: "viewfinder"
        case .brush: "paintbrush"
        case .linear: "square.lefthalf.filled"
        case .radial: "circle.lefthalf.filled"
        case .color: "eyedropper"
        case .luminance: "sun.max"
        case .depth: "square.3.layers.3d"
        case .people: "person.2"
        }
    }
}
