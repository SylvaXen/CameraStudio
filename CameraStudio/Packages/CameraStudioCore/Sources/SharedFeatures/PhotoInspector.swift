import SharedContracts
import SwiftUI

/// 右侧显示当前工具的控件。编辑分类和子项均可在原位展开。
struct PhotoInspector: View {
    @Environment(\.studioLanguage) private var l
    @Environment(\.colorScheme) private var scheme
    private var palette: StudioPalette { StudioPalette(scheme: scheme) }
    @Bindable var model: WorkbenchModel
    var showsToolPicker = false
    let onRetouchBrushSizeEditingChanged: (Bool) -> Void
    @State private var curveChannel: CurveChannel? = .rgb
    @State private var colorBand = 0
    @State private var gradeBand = 0
    @State private var luminanceMix = false
    @State private var retouchSizePresetRevision = 0

    var body: some View {
        VStack(spacing: 0) {
            heading
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    switch model.tool {
                    case .presets: PhotoPresetsPanel(model: model)
                    case .edit: editPanel
                    case .retouch: retouchPanel
                    case .masks: masksPanel
                    case .crop, .info: EmptyView()
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(model.tool)
            .disabled(model.tool != .presets && !model.hasLoadedEdits)
        }
    }

    private var heading: some View {
        HStack(spacing: 6) {
            if showsToolPicker {
                InspectorToolPicker(model: model)
            } else {
                Text(l.text(model.tool.title)).font(.system(size: 13, weight: .semibold))
            }
            Spacer()
            Button {
                model.undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .help(l.text("撤销 ⌘Z")).disabled(!model.canUndo)
            Button {
                model.redo()
            } label: {
                Image(systemName: "arrow.uturn.forward")
            }
            .help(l.text("重做 ⇧⌘Z")).disabled(!model.canRedo)
            if model.tool == .edit {
                Menu {
                    Button(l.text("重置所有调整")) { model.change { $0 = PhotoAdjustments() } }
                        .disabled(model.edits == PhotoAdjustments())
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(l.text("调整选项"))
            }
        }.buttonStyle(.borderless).controlSize(.small).padding(.horizontal, 12).frame(height: 42)
    }

    private var editPanel: some View {
        // 主分类以统一图标和留白建立层次，折叠项仍可直接在原位展开。
        VStack(alignment: .leading, spacing: 22) {
            EditGroup("影调", icon: "sun.max", open: true, isSection: true) { tonePanel }
            EditGroup("颜色", icon: "paintpalette", open: true, isSection: true) { colorPanel }
            EditGroup("人像", icon: "person.crop.circle", open: true, isSection: true) { portraitPanel }
            EditGroup("细节", icon: "magnifyingglass", open: true, isSection: true) { detailPanel }
            EditGroup("光学", icon: "camera.aperture", open: true, isSection: true) { opticsPanel }
        }
    }

    private var portraitPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(l.text("自然美颜"), systemImage: "sparkles") {
                    model.change {
                        $0[portrait: .smoothing] = 30
                        $0[portrait: .skinLight] = 18
                        $0[portrait: .redness] = 15
                        $0[portrait: .underEye] = 20
                        $0[portrait: .eyeDetail] = 12
                    }
                }
                Spacer()
                Button(l.text("重置人像")) {
                    model.change { edits in
                        for control in PortraitControl.allCases { edits[portrait: control] = 0 }
                    }
                }.disabled(!model.edits.hasPortraitAdjustments)
            }.controlSize(.small)
            if model.edits.hasPortraitAdjustments && model.detectedPortraitFaceCount == 0 {
                Text(l.text("未检测到可调整的人脸")).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(PortraitControl.allCases, id: \.self) { control in
                number(
                    control.title,
                    value: Binding(
                        get: { model.edits[portrait: control] },
                        set: { value in
                            model.change { $0[portrait: control] = value }
                        }), range: control == .warmth ? -100...100 : 0...100)
            }
        }
    }

    private var tonePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            RGBPlot(channels: model.histogram).frame(height: 62)
                .accessibilityLabel(l.text("当前预览的 RGB 直方图"))
            HStack {
                Button {
                    Task { await model.autoAdjust(light: true) }
                } label: {
                    Label(l.text("自动"), systemImage: "wand.and.stars")
                }
                .help(l.text("自动光线和颜色"))
                Spacer()
                pill("黑白", on: model.edits.blackWhite) { model.change { $0.blackWhite.toggle() } }
            }
            ForEach(
                [PhotoControl.exposure, .contrast, .midtones, .highlights, .shadows], id: \.self
            ) { control($0) }
            EditGroup("白场与黑场", icon: "circle.lefthalf.filled") {
                control(.whites)
                control(.blacks)
            }
            EditGroup("点曲线", icon: "waveform.path") { curvePanel }
            EditGroup("HDR 与 SDR", icon: "display") {
                Picker(l.text("HDR 上限"), selection: binding(\.hdrLimit)) {
                    ForEach(HDRLimit.allCases, id: \.self) { limit in
                        Text(verbatim: hdrLimitLabel(limit)).tag(limit)
                    }
                }.pickerStyle(.menu)
                sdrSettings
            }
            if model.edits.highlightCompression {
                Toggle(l.text("高光扩展"), isOn: binding(\.highlightCompression))
            }
        }
    }

    private var detailPanel: some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(
                [PhotoControl.sharpness, .noise, .colorNoise, .clarity, .dehaze, .vignette],
                id: \.self
            ) { control($0) }
            // 精简新照片的工具入口，旧照片已有的效果仍可查看和清除。
            let savedEffects = [PhotoControl.texture, .grain, .glow].filter { model.edits[$0] != 0 }
            if !savedEffects.isEmpty {
                EditGroup("已有调整", icon: "clock") {
                    ForEach(savedEffects, id: \.self) { effect in
                        control(effect).onDisappear(perform: model.finishEdit)
                    }
                }
            }
            if model.edits.lens != LensEffect() {
                EditGroup("镜头模糊", icon: "camera.filters") { lensPanel }
            }
        }
    }

    private func hdrLimitLabel(_ limit: HDRLimit) -> String {
        switch limit {
        case .off: l.text("关闭")
        case .full: l.text("完整范围")
        default: "+\(limit.rawValue) EV"
        }
    }

    private var sdrSettings: some View {
        EditGroup("SDR 设置", icon: "slider.horizontal.3") {
            Toggle(l.text("预览 SDR 显示效果"), isOn: $model.previewsSDR)
                #if os(macOS)
                    .toggleStyle(.checkbox)
                #endif
            VStack(spacing: 11) {
                ForEach(SDRControl.allCases, id: \.self) { control in
                    number(
                        control.title,
                        value: Binding(
                            get: { model.edits[sdr: control] },
                            set: { value in
                                model.change { $0[sdr: control] = value }
                            }), range: -100...100)
                }
            }
            .disabled(!model.previewsSDR)
        }
    }

    private var curvePanel: some View {
        let isSDRHDR = curveChannel == nil
        let key = curveChannel.map { model.edits.curveKey(for: $0) } ?? ToneCurve.sdrHDRKey
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                ForEach(CurveChannel.allCases, id: \.self) { channel in
                    swatch(channel.color, title: channel.title, selected: channel == curveChannel) {
                        model.finishEdit()
                        curveChannel = channel
                    }
                }
                Button {
                    model.finishEdit()
                    curveChannel = nil
                } label: {
                    Image(systemName: "circle.lefthalf.filled")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(isSDRHDR ? Color.primary : .secondary)
                        .frame(width: 24, height: 24)
                        .background(
                            isSDRHDR ? Color.primary.opacity(0.15) : .clear,
                            in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(l.text("SDR／HDR 曲线"))
                .accessibilityLabel(l.text("SDR／HDR 曲线"))
                .accessibilityAddTraits(isSDRHDR ? .isSelected : [])
                Spacer()
                Button {
                    model.change { $0.curves[key] = nil }
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }.buttonStyle(.plain).help(l.text("重置曲线"))
            }
            DirectCurve(
                points: Binding(
                    get: { model.edits.curves[key] ?? ToneCurve.identity },
                    set: { points in
                        model.change {
                            $0.curves[key] = points == ToneCurve.identity ? nil : points
                        }
                    }), tint: curveChannel?.color ?? .primary, isSDRHDR: isSDRHDR,
                begin: model.beginEdit, end: model.finishEdit
            )
            .id(key)
        }
    }

    private var colorPanel: some View {
        VStack(alignment: .leading, spacing: 13) {
            Picker(l.text("配置文件"), selection: binding(\.profile)) {
                ForEach(PhotoProfile.allCases, id: \.self) { profile in
                    Text(l.text(profile.title)).tag(profile)
                }
            }
            HStack {
                Picker(
                    l.text("白平衡"),
                    selection: Binding(
                        get: { model.edits.whiteBalance },
                        set: model.setWhiteBalance)
                ) {
                    ForEach(WhiteBalance.allCases, id: \.self) { Text(l.text($0.title)).tag($0) }
                }
                eyedropper(.whiteBalance, title: "从照片取样")
            }
            control(.temperature)
            control(.tint)
            control(.vibrance)
            control(.saturation)
            mixerPanel
            EditGroup("点颜色", icon: "eyedropper") {
                Button(
                    model.edits.pointColor.sample == nil ? l.text("选择照片中的颜色") : l.text("重新取样"),
                    systemImage: model.pendingInput == .color ? "eyedropper.halffull" : "eyedropper"
                ) {
                    model.activateInput(.color)
                }
                .buttonStyle(.bordered)
                .accessibilityAddTraits(model.pendingInput == .color ? .isSelected : [])
                if model.edits.pointColor.sample != nil {
                    number("色相", value: binding(\.pointColor.mix.hue), range: -90...90)
                    number("饱和度", value: binding(\.pointColor.mix.saturation), range: -100...100)
                    number("明亮度", value: binding(\.pointColor.mix.luminance), range: -100...100)
                    number("范围", value: binding(\.pointColor.range), range: 1...100)
                    Button(l.text("清除取样")) { model.change { $0.pointColor = PointColor() } }
                }
            }
            gradePanel
        }
    }

    private var mixerPanel: some View {
        EditGroup("混色器", icon: "slider.horizontal.3") {
            Picker(l.text("调整"), selection: $luminanceMix) {
                Text(l.text("颜色")).tag(false)
                Text(l.text("明亮度")).tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            HStack(spacing: 6) {
                ForEach(0..<8) { index in
                    swatch(
                        Self.bandColors[index], title: Self.bandNames[index],
                        selected: index == colorBand
                    ) { colorBand = index }
                }
            }.frame(maxWidth: .infinity)
            if !luminanceMix {
                number("色相", value: mixBinding(\.hue), range: -90...90)
                number("饱和度", value: mixBinding(\.saturation), range: -100...100)
            }
            number("明亮度", value: mixBinding(\.luminance), range: -100...100)
        }
    }

    private var gradePanel: some View {
        EditGroup("颜色分级", icon: "circle.grid.2x2") {
            Picker(l.text("影调范围"), selection: $gradeBand) {
                Image(systemName: "circle.hexagongrid.fill").tag(0).accessibilityLabel(l.text("全部"))
                Text(l.text("阴影")).tag(1)
                Text(l.text("中间调")).tag(2)
                Text(l.text("高光")).tag(3)
                Text(l.text("全局")).tag(4)
            }.pickerStyle(.segmented).labelsHidden()
            if gradeBand == 0 {
                wheel("中间调", key: \.grading.midtones)
                HStack(spacing: 9) {
                    wheel("阴影", key: \.grading.shadows)
                    wheel("高光", key: \.grading.highlights)
                }
            } else if gradeBand == 1 {
                wheel("阴影", key: \.grading.shadows)
            } else if gradeBand == 2 {
                wheel("中间调", key: \.grading.midtones)
            } else if gradeBand == 3 {
                wheel("高光", key: \.grading.highlights)
            } else {
                wheel("全局", key: \.grading.global)
            }
            number("混合", value: binding(\.grading.blending), range: 0...100, reset: 50)
            number("平衡", value: binding(\.grading.balance), range: -100...100)
        }
    }

    private func wheel(_ title: String, key: WritableKeyPath<PhotoAdjustments, ColorWheel>)
        -> some View
    {
        VStack(spacing: 6) {
            Text(l.text(title)).font(.caption).foregroundStyle(.secondary)
            GradingWheel(value: binding(key), begin: model.beginEdit, end: model.finishEdit)
                .frame(width: gradeBand == 0 ? 80 : 130, height: gradeBand == 0 ? 80 : 130)
            number("亮度", value: binding(key.appending(path: \.luminance)), range: -100...100)
        }.frame(maxWidth: .infinity)
    }

    private var lensPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(l.text("应用"), isOn: binding(\.lens.enabled))
            if model.edits.lens.enabled {
                number("模糊量", value: binding(\.lens.amount), range: 0...100, reset: 50)
                Text(l.text("焦外成像")).fontWeight(.medium)
                HStack {
                    ForEach(BokehShape.allCases, id: \.self) { shape in
                        Button {
                            model.change { $0.lens.shape = shape }
                        } label: {
                            Image(systemName: shape.icon)
                                .frame(maxWidth: .infinity, minHeight: 27)
                                .background(
                                    Color.primary.opacity(
                                        model.edits.lens.shape == shape ? 0.23 : 0.06),
                                    in: RoundedRectangle(cornerRadius: 5))
                        }.buttonStyle(.plain).help(l.text(shape.title)).accessibilityLabel(
                            l.text(shape.title))
                    }
                }
                number("猫眼", value: binding(\.lens.catEye), range: 0...100)
                number("散景增强", value: binding(\.lens.boost), range: 0...100, reset: 50)
                HStack {
                    Text(l.text(model.hasDepth ? "照片深度" : "手动焦点范围")).fontWeight(.medium)
                    Spacer()
                    eyedropper(.focus, title: "选择焦点")
                }
                number(
                    "近端",
                    value: Binding(
                        get: { model.edits.lens.start },
                        set: { value in
                            model.change { $0.lens.start = min(value, $0.lens.end - 1) }
                        }), range: 0...99, reset: 15)
                number(
                    "远端",
                    value: Binding(
                        get: { model.edits.lens.end },
                        set: { value in
                            model.change { $0.lens.end = max(value, $0.lens.start + 1) }
                        }), range: 1...100, reset: 65)
                Toggle(l.text("可视化深度"), isOn: $model.showDepth)
                Surface("优化", icon: "paintbrush.pointed") {
                    HStack {
                        pill("聚焦", on: model.pendingInput == .refine && model.eraseBrush) {
                            refine(focus: true)
                        }
                        pill("模糊", on: model.pendingInput == .refine && !model.eraseBrush) {
                            refine(focus: false)
                        }
                    }
                    brushSettings
                    Toggle(
                        l.text("自动蒙版"),
                        isOn: Binding(
                            get: { model.edits.lens.automaticMask == true },
                            set: { on in model.change { $0.lens.automaticMask = on ? true : nil } }
                        ))
                }
            }
        }
    }

    private var opticsPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(l.text("删除色差"), isOn: binding(\.chromaticCorrection))
            if model.edits.chromaticCorrection { control(.chromatic) }
            Toggle(l.text("启用镜头校正"), isOn: binding(\.lensCorrection))
            if model.edits.lensCorrection { control(.distortion) }
        }
    }

    private var retouchPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(l.text("修复方式"), selection: $model.retouchMode) {
                ForEach(RetouchMode.allCases, id: \.self) { Text(l.text($0.title)).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            retouchBrushSizeSettings
            Surface(model.retouchMode.title, icon: "eraser") {
                Toggle(l.text("检测对象"), isOn: $model.detectRetouchObject)
                    .onChange(of: model.detectRetouchObject) { _, active in
                        if !active {
                            model.retouchPeopleOnly = false
                        }
                    }
                if model.detectRetouchObject {
                    Toggle(l.text("仅人物"), isOn: $model.retouchPeopleOnly)
                }
                brushDynamics
                Toggle(l.text("显示叠加"), isOn: $model.showOverlay)
                eyedropper(.retouchSource, title: "选择纹理来源")
                Text(l.text("在照片上涂抹，使用邻近纹理修复"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(model.edits.retouches.enumerated()), id: \.element.id) { index, stroke in
                HStack {
                    Label(
                        l.format("%@ 笔划", l.text(stroke.mode.title)) + "  \(index + 1)",
                        systemImage: "paintbrush")
                    Spacer()
                    Button {
                        model.change { $0.retouches.removeAll { $0.id == stroke.id } }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.plain).help(l.text("删除"))
                }.padding(5)
            }
        }
    }

    private var retouchBrushSizeSettings: some View {
        Surface("画笔大小", icon: "paintbrush") {
            HStack(spacing: 6) {
                // 常用尺寸和自定义输入共用画笔大小，保存笔划时记录当时的值。
                ForEach([5.0, 15, WorkbenchModel.defaultBrushSize, 50, 75], id: \.self) { size in
                    let selected = model.brushSize == size
                    let title = l.format("画笔大小 %@", size.formatted(.number.locale(l.locale)))
                    let diameter = 4 + size * 0.24
                    Button {
                        // 选择常用尺寸时丢弃数值框中尚未提交的输入。
                        retouchSizePresetRevision += 1
                        onRetouchBrushSizeEditingChanged(false)
                        model.brushSize = size
                    } label: {
                        // 圆点只表示相对大小，整格都可以点击。
                        ZStack {
                            Circle()
                                .fill(selected ? palette.accent : Color.secondary)
                                .frame(width: diameter, height: diameter)
                            Circle()
                                .strokeBorder(selected ? palette.accent : .clear, lineWidth: 1.5)
                                .frame(width: diameter + 8, height: diameter + 8)
                        }
                        .frame(maxWidth: .infinity, minHeight: retouchSizeButtonHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(title)
                    .accessibilityLabel(title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            ParameterRow(title: "自定义", value: $model.brushSize,
                         range: WorkbenchModel.brushSizeRange, reset: WorkbenchModel.defaultBrushSize,
                         onEditingChanged: onRetouchBrushSizeEditingChanged)
                .id(retouchSizePresetRevision)
                .onDisappear { onRetouchBrushSizeEditingChanged(false) }
        }
    }

    private var retouchSizeButtonHeight: CGFloat {
        #if os(iOS)
        44
        #else
        32
        #endif
    }

    private var masksPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6
            ) {
                ForEach(
                    [MaskKind.subject, .sky, .background, .brush, .linear, .radial], id: \.self
                ) { kind in
                    Button {
                        addMask(kind)
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: kind.icon).font(.system(size: 18))
                            Text(l.text(kind.title)).font(.caption)
                        }
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(
                            Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain)
                }
            }
            Menu(l.text("更多蒙版")) {
                ForEach([MaskKind.object, .color, .luminance, .depth, .people], id: \.self) {
                    kind in
                    Button {
                        addMask(kind)
                    } label: {
                        Label(l.text(kind.title), systemImage: kind.icon)
                    }
                    .disabled(kind == .depth && !model.hasDepth)
                }
            }
            if !model.edits.masks.isEmpty {
                Divider()
                Toggle(l.text("显示蒙版叠加"), isOn: $model.showMaskOverlay)
                Picker(l.text("蒙版"), selection: $model.selectedMaskID) {
                    ForEach(Array(model.edits.masks.enumerated()), id: \.element.id) {
                        index, mask in
                        Text("\(index + 1). " + l.text(mask.kind.title)).tag(Optional(mask.id))
                    }
                }
            }
            if let mask = model.selectedMask {
                Surface(mask.kind.title, icon: mask.kind.icon) {
                    if mask.kind == .brush {
                        Toggle(l.text("擦除"), isOn: $model.eraseBrush)
                        brushSettings
                    }
                    if [.depth, .luminance, .color].contains(mask.kind) {
                        number("下限", value: maskBinding(mask, \.low), range: 0...100, reset: 20)
                        number("上限", value: maskBinding(mask, \.high), range: 0...100, reset: 80)
                    }
                    if [.sky, .landscape].contains(mask.kind) {
                        Text(l.text("按位置与颜色估算区域")).foregroundStyle(.secondary).font(.caption)
                    }
                    if [.object, .color, .brush, .linear, .radial].contains(mask.kind) {
                        Text(l.text("在照片上指定区域")).foregroundStyle(.secondary).font(.caption)
                    }
                    Toggle(l.text("反相"), isOn: maskBinding(mask, \.inverted))
                    number("曝光", value: maskBinding(mask, \.exposure), range: -100...100)
                    number("对比度", value: maskBinding(mask, \.contrast), range: -100...100)
                    number("饱和度", value: maskBinding(mask, \.saturation), range: -100...100)
                    Button(l.text("删除蒙版"), role: .destructive) {
                        model.change { $0.masks.removeAll { $0.id == mask.id } }
                    }
                }
            }
        }
    }

    private var brushSettings: some View {
        VStack(spacing: 8) {
            ParameterRow(title: "大小", value: $model.brushSize,
                         range: WorkbenchModel.brushSizeRange, reset: WorkbenchModel.defaultBrushSize)
            brushDynamics
        }
    }

    @ViewBuilder private var brushDynamics: some View {
        ParameterRow(title: "羽化", value: $model.brushFeather, range: 0...100, reset: 65)
        ParameterRow(title: "流量", value: $model.brushFlow, range: 1...100, reset: 100)
    }

    private func addMask(_ kind: MaskKind) {
        model.eraseBrush = false
        model.addMask(kind)
    }

    private func refine(focus: Bool) {
        if model.pendingInput != .refine { model.activateInput(.refine) }
        model.eraseBrush = focus
    }

    private func eyedropper(_ input: WorkbenchModel.CanvasInput, title: String) -> some View {
        Button {
            model.activateInput(input)
        } label: {
            Image(systemName: model.pendingInput == input ? "eyedropper.halffull" : "eyedropper")
        }.help(l.text(title)).accessibilityLabel(l.text(title))
            .accessibilityAddTraits(model.pendingInput == input ? .isSelected : [])
    }

    private func binding<Value>(_ key: WritableKeyPath<PhotoAdjustments, Value>) -> Binding<Value> {
        Binding(
            get: { model.edits[keyPath: key] },
            set: { value in model.change { $0[keyPath: key] = value } })
    }

    private func mixBinding(_ key: WritableKeyPath<ColorMix, Double>) -> Binding<Double> {
        let index = colorBand
        return Binding(
            get: { (model.edits.mixer[index] ?? ColorMix())[keyPath: key] },
            set: { value in
                model.change {
                    var mix = $0.mixer[index] ?? ColorMix()
                    mix[keyPath: key] = value
                    $0.mixer[index] = mix == ColorMix() ? nil : mix
                }
            })
    }

    private func maskBinding<Value>(_ mask: PhotoMask, _ key: WritableKeyPath<PhotoMask, Value>)
        -> Binding<Value>
    {
        Binding(
            get: { (model.edits.masks.first { $0.id == mask.id } ?? mask)[keyPath: key] },
            set: { value in
                model.editMask(mask.id) {
                    $0[keyPath: key] = value
                    $0.low = min($0.low, $0.high)
                }
            })
    }

    private func control(_ control: PhotoControl) -> some View {
        number(
            control.title,
            value: Binding(
                get: { model.edits[control] },
                set: { value in
                    model.change { $0[control] = value }
                }), range: control.range)
    }

    private func number(
        _ title: String, value: Binding<Double>, range: ClosedRange<Double>,
        reset: Double = 0
    ) -> some View {
        ParameterRow(
            title: title, value: value, range: range, reset: reset,
            onEditingChanged: { $0 ? model.beginEdit() : model.finishEdit() })
    }

    private func swatch(_ color: Color, title: String, selected: Bool, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            Circle().strokeBorder(color, lineWidth: 1.6)
                .background(selected ? color : .clear, in: Circle())
                .overlay { if selected { Circle().fill(palette.panel).frame(width: 4, height: 4) } }
                .frame(width: 17, height: 17)
                // 空心色环的内部也属于按钮的点击区域。
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(l.text(title))
        .accessibilityLabel(l.text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func pill(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(l.text(title)).fontWeight(on ? .semibold : .regular) }
            .tint(on ? palette.accent : .secondary)
    }

    private static let bandColors: [Color] = [
        .red, .orange, .yellow, .green, .cyan, .blue, .purple, .pink,
    ]
    private static let bandNames = ["红色", "橙色", "黄色", "绿色", "青色", "蓝色", "紫色", "洋红"]
}

/// 窄屏用一个菜单切换工作模式，局部绘制模式也能保持画布可见。
struct InspectorToolPicker: View {
    @Environment(\.studioLanguage) private var l
    let model: WorkbenchModel

    var body: some View {
        Menu {
            ForEach(WorkbenchModel.Tool.allCases.filter { $0 != .crop }, id: \.self) { tool in
                Button(l.text(tool.title), systemImage: tool.icon) { model.tool = tool }
                    .disabled(tool.requiresPhoto && !model.hasLoadedEdits)
            }
        } label: {
            HStack(spacing: 6) {
                Label(l.text(model.tool.title), systemImage: model.tool.icon)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .font(.subheadline.weight(.semibold))
            .frame(minHeight: 34)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(l.text("编辑工具"))
        .accessibilityValue(l.text(model.tool.title))
    }
}
