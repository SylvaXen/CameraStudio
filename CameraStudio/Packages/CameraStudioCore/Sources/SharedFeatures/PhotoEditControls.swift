import SwiftUI
import SharedContracts

struct StudioPalette {
    let scheme: ColorScheme

    // 从 SwiftUI 的系统外观取值，窗口切换明暗模式时会重新计算灰阶。
    var accent: Color { gray(light: 0.27, dark: 0.82) }
    var panel: Color { gray(light: 0.95, dark: 0.16) }
    var toolbar: Color { gray(light: 0.90, dark: 0.21) }
    var canvas: Color { gray(light: 0.85, dark: 0.10) }
    var plot: Color { gray(light: 0.91, dark: 0.12) }

    private func gray(light: Double, dark: Double) -> Color {
        Color(white: scheme == .dark ? dark : light)
    }
}

struct Surface<Content: View>: View {
    @Environment(\.studioLanguage) private var l
    let title: String
    let icon: String
    @ViewBuilder let content: () -> Content

    init(_ title: String, icon: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(l.text(title), systemImage: icon).font(.system(size: 11, weight: .semibold))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
    }
}

struct EditGroup<Content: View>: View {
    @Environment(\.studioLanguage) private var l
    @Environment(\.colorScheme) private var scheme
    let title: String
    let icon: String
    let isSection: Bool
    @State private var open: Bool
    @ViewBuilder let content: () -> Content

    init(_ title: String, icon: String, open: Bool = false, isSection: Bool = false,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.icon = icon
        self.isSection = isSection
        self._open = State(initialValue: open)
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { open.toggle() } label: {
                // 把手势区域扩展到整行，标题、留白与末尾箭头触发同一个动作。
                HStack(spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: isSection ? 24 : 18, height: 24)
                        .foregroundStyle(isSection ? StudioPalette(scheme: scheme).accent : .secondary)
                        .background(isSection ? Color.primary.opacity(0.08) : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityHidden(true)
                    Text(l.text(title))
                        .font(isSection ? .subheadline.weight(.semibold) : .body)
                    Spacer(minLength: 8)
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSection ? .isHeader : [])
            .accessibilityValue(l.text(open ? "已展开" : "已收起"))
            if open {
                VStack(alignment: .leading, spacing: 11, content: content)
            }
        }
    }

    private var rowHeight: CGFloat {
        #if os(iOS)
        44
        #else
        isSection ? 28 : 25
        #endif
    }
}

struct ParameterRow: View {
    @Environment(\.studioLanguage) private var l
    @Environment(\.colorScheme) private var scheme
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var reset: Double = 0
    var onEditingChanged: (Bool) -> Void = { _ in }
    @State private var draft = ""
    @State private var startingDraft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(l.text(title)).onTapGesture(count: 2) { value = reset }
                    .help(l.text("双击参数名恢复默认值"))
                Spacer()
                TextField(l.text("数值"), text: $draft)
                    #if os(iOS)
                    .keyboardType(.numbersAndPunctuation)
                    #endif
                    .textFieldStyle(.plain).multilineTextAlignment(.trailing)
                    .monospacedDigit().foregroundStyle(.secondary).frame(width: 49)
                    .focused($focused).onSubmit { focused = false }
                    .accessibilityLabel(l.format("%@ 数值", l.text(title)))
            }.font(.system(size: 11))
            Slider(value: $value, in: range, onEditingChanged: onEditingChanged)
                .controlSize(.small).tint(StudioPalette(scheme: scheme).accent).accessibilityLabel(l.text(title))
        }
        .onAppear { draft = formatted }
        .onChange(of: value) { _, _ in if !focused { draft = formatted } }
        .onChange(of: l) { _, _ in if !focused { draft = formatted } }
        .onChange(of: focused) { _, active in
            if active { startingDraft = draft; onEditingChanged(true) }
            else {
                if draft != startingDraft, let number = try? Double(draft, format: .number.locale(l.locale)), number.isFinite {
                    value = min(range.upperBound, max(range.lowerBound, number))
                }
                draft = formatted
                onEditingChanged(false)
            }
        }
    }

    private var formatted: String {
        value.formatted(.number.grouping(.never).precision(.fractionLength(0...1)).locale(l.locale))
    }
}

struct RGBPlot: View {
    @Environment(\.colorScheme) private var scheme
    let channels: [[Double]]
    var body: some View {
        Canvas { context, size in
            let colors = [Color(red: 0.94, green: 0.49, blue: 0.40), Color(red: 0.31, green: 0.68, blue: 0.47),
                          Color(red: 0.54, green: 0.64, blue: 0.91)]
            let floor = size.height - 4
            for (channel, color) in zip(channels, colors) where !channel.isEmpty {
                let binWidth = (size.width - 10) / CGFloat(channel.count)
                let bars = Path { path in
                    for (index, value) in channel.enumerated() where value > 0 {
                        let x = 5 + (CGFloat(index) + 0.5) * binWidth
                        path.move(to: CGPoint(x: x, y: floor))
                        path.addLine(to: CGPoint(x: x, y: floor - value * (size.height - 9)))
                    }
                }
                var layer = context
                layer.blendMode = scheme == .dark ? .screen : .multiply
                layer.stroke(bars, with: .color(color.opacity(0.72)), lineWidth: max(1, binWidth * 0.72))
            }
        }.background(StudioPalette(scheme: scheme).plot, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct PresetTile: View {
    @Environment(\.studioLanguage) private var l
    let model: WorkbenchModel
    let preset: StudioPreset
    let active: Bool
    @State private var thumbnail: CGImage?

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { bounds in
                ZStack {
                    RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.07))
                    if let thumbnail {
                        Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
                            .frame(width: bounds.size.width, height: bounds.size.height).clipped()
                    } else { Image(systemName: "photo").foregroundStyle(.tertiary) }
                }.clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(active ? Color.primary.opacity(0.6) : .clear, lineWidth: 2))
            }.aspectRatio(1.22, contentMode: .fit)
            Text(l.text(preset.title)).font(.system(size: 10)).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .task(id: model.selectedID) {
            thumbnail = nil
            guard let asset = model.selectedAsset else { return }
            let result = await model.presetThumbnail(preset, for: asset)
            if !Task.isCancelled { thumbnail = result }
        }
    }
}

struct DirectCurve: View {
    @Environment(\.studioLanguage) private var l
    @Environment(\.colorScheme) private var scheme
    @Binding var points: [PhotoPoint]
    let tint: Color
    let isSDRHDR: Bool
    let begin: () -> Void
    let end: () -> Void
    @State private var dragging: Int?
    @State private var selected: Int?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 6) {
            plot
            if isSDRHDR {
                HStack(spacing: 0) {
                    Text("SDR").frame(maxWidth: .infinity)
                    Text("HDR").frame(maxWidth: .infinity)
                }
                .font(.caption2.monospaced().weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            }
        }
    }

    private var plot: some View {
        Canvas { context, size in
            let divisions = isSDRHDR ? 8 : 4
            if isSDRHDR {
                let boundary = ToneCurve.referenceWhitePosition
                let x = size.width * boundary
                let y = size.height * (1 - boundary)
                let hdrRegion = Path(CGRect(x: x, y: 0, width: size.width - x, height: size.height))
                context.fill(hdrRegion, with: .color(.primary.opacity(0.08)))
                // 两条轴共用参考白刻度，竖线分隔输入的 SDR 和 HDR 范围。
                let reference = Path { path in
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(reference, with: .color(.primary.opacity(0.38)), lineWidth: 1)
                let identity = Path { path in
                    path.move(to: CGPoint(x: 0, y: size.height))
                    path.addLine(to: CGPoint(x: size.width, y: 0))
                }
                context.stroke(identity, with: .color(.primary.opacity(0.28)), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
            }
            var grid = Path()
            for index in 1..<divisions where !isSDRHDR || index != divisions / 2 {
                let position = Double(index) / Double(divisions)
                let x = position * size.width, y = position * size.height
                grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: size.height))
                grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(grid, with: .color(.primary.opacity(0.18)), lineWidth: 0.6)
            let data = ToneCurve.samples(points, count: 160)
            let line = Path { path in
                path.addLines(data.enumerated().map { i, y in
                    CGPoint(x: CGFloat(i) / CGFloat(data.count - 1) * size.width, y: (1 - y) * size.height)
                })
            }
            context.stroke(line, with: .color(tint), lineWidth: 1.6)
            if focused, let selected, points.indices.contains(selected) {
                let p = points[selected], x = p.x * size.width, y = (1 - p.y) * size.height
                context.fill(Path(ellipseIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6)), with: .color(.primary))
            }
        }.frame(height: isSDRHDR ? 205 : 162)
            .background(StudioPalette(scheme: scheme).plot, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
            .overlay { GeometryReader { bounds in
                Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged {
                    drag($0.location, size: bounds.size)
                }.onEnded { _ in
                    if dragging != nil { end() }
                    dragging = nil
                })
            }}
            .focusable().focusEffectDisabled().focused($focused)
            .onKeyPress(.delete) {
                guard let selected, selected > 0, selected < points.count - 1 else { return .ignored }
                points.remove(at: selected)
                self.selected = nil
                return .handled
            }
            .accessibilityLabel(l.text(isSDRHDR ? "SDR／HDR 曲线" : "点曲线"))
            .help(l.text("在曲线图上拖动调整，按 Delete 删除所选内部点"))
    }

    private func drag(_ location: CGPoint, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let x = min(1, max(0, location.x / size.width)), y = min(1, max(0, 1 - location.y / size.height))
        var next = points
        if dragging == nil {
            if let existing = next.firstIndex(where: { abs($0.x - x) <= 9 / size.width }) {
                dragging = existing
            } else if next.count < 24, let insertion = next.firstIndex(where: { $0.x > x }) {
                next.insert(PhotoPoint(x, y), at: insertion)
                dragging = insertion
            }
            guard dragging != nil else { return }
            focused = true
            begin()
        }
        guard let index = dragging, next.indices.contains(index) else { return }
        selected = index
        if index > 0 && index < next.count - 1 {
            let low = next[index - 1].x + 0.001, high = next[index + 1].x - 0.001
            if low <= high { next[index].x = min(high, max(low, x)) }
        }
        next[index].y = y
        points = next
    }
}

struct GradingWheel: View {
    @Binding var value: ColorWheel
    let begin: () -> Void
    let end: () -> Void
    @State private var dragging = false

    var body: some View {
        GeometryReader { bounds in
            let radius = min(bounds.size.width, bounds.size.height) / 2 - 4
            let center = CGPoint(x: bounds.size.width / 2, y: bounds.size.height / 2)
            let angle = value.hue * 2 * Double.pi
            let p = CGPoint(x: center.x + cos(angle) * radius * value.saturation / 100,
                            y: center.y - sin(angle) * radius * value.saturation / 100)
            ZStack {
                AngularGradient(colors: [.red, .purple, .blue, .cyan, .green, .yellow, .red], center: .center)
                    .clipShape(Circle()).padding(4)
                    .overlay { Circle().fill(RadialGradient(colors: [.white, .white.opacity(0)], center: .center,
                                                           startRadius: 0, endRadius: radius)).padding(4) }
                Circle().fill(.white).overlay(Circle().strokeBorder(.black.opacity(0.6), lineWidth: 1))
                    .frame(width: 9, height: 9).position(p)
            }.contentShape(Circle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    if !dragging { dragging = true; begin() }
                    let x = drag.location.x - center.x, y = center.y - drag.location.y
                    let angle = atan2(y, x) / (2 * .pi)
                    var updated = value
                    updated.hue = angle < 0 ? angle + 1 : angle
                    updated.saturation = min(100, hypot(x, y) / max(1, radius) * 100)
                    value = updated
                }.onEnded { _ in dragging = false; end() })
        }
    }
}
