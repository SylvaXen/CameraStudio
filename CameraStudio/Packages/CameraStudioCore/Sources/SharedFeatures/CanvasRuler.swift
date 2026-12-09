import SwiftUI

/// 刻度使用像素坐标。标尺以实际绘制的图像边缘为零点，跟随画布变焦和平移。
struct CanvasRuler: View {
    @Environment(\.colorScheme) private var scheme
    let horizontal: Bool
    let origin: CGFloat
    let pointsPerPixel: CGFloat

    var body: some View {
        Canvas { context, size in
            guard pointsPerPixel > 0, pointsPerPixel.isFinite else { return }
            let length = horizontal ? size.width : size.height
            let cross = horizontal ? size.height : size.width
            let pixelSpacing = 72 / pointsPerPixel
            let magnitude = pow(10, floor(log10(max(1, pixelSpacing))))
            let multiplier = [1.0, 2, 5, 10].first { $0 * magnitude >= pixelSpacing } ?? 10
            let major = max(1, multiplier * magnitude)
            let minor = max(1, major / 5)
            let start = Int(floor(-origin / pointsPerPixel / minor))
            let end = Int(ceil((length - origin) / pointsPerPixel / minor))

            var marks = Path()
            for index in start...end {
                let pixel = Double(index) * minor
                let place = origin + pixel * pointsPerPixel
                let isMajor = abs(pixel.truncatingRemainder(dividingBy: major)) < 0.01
                let inset = cross - (isMajor ? 8 : 4)
                marks.move(to: horizontal ? CGPoint(x: place, y: inset) : CGPoint(x: inset, y: place))
                marks.addLine(to: horizontal ? CGPoint(x: place, y: cross) : CGPoint(x: cross, y: place))
                if isMajor {
                    let label = Text(Int(pixel).formatted(.number.grouping(.never)))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(Color.primary.opacity(0.68))
                    if horizontal {
                        context.draw(label, at: CGPoint(x: place + 3, y: 6), anchor: .leading)
                    } else {
                        var turned = context
                        turned.translateBy(x: 7, y: place + 3)
                        turned.rotate(by: .degrees(-90))
                        turned.draw(label, at: .zero, anchor: .trailing)
                    }
                }
            }
            context.stroke(marks, with: .color(.primary.opacity(0.35)), lineWidth: 0.5)
        }
        .background(StudioPalette(scheme: scheme).toolbar)
        .clipped()
        .accessibilityHidden(true)
    }
}
