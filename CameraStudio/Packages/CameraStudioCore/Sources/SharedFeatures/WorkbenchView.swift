import SwiftUI
import SharedContracts

/// 左侧工具、中间文档和右侧停靠面板各自有清楚的边界。
/// 打开与保存文件的系统选择器由平台注入，共享界面不依赖 AppKit 或 UIKit。
public struct WorkbenchView: View {
    @Environment(\.colorScheme) private var colorScheme
    private var l: StudioLanguage { model.language }
    @State private var metadataSearch = ""
    @State private var libraryMode = false
    @State private var showsCameraCard = false
    @State private var zoom: CGFloat = 1
    @State private var displayedScale: CGFloat?
    @State private var adjustsRetouchBrushSize = false
    @State private var showsCompactInspector = true
    @State private var pendingExport: (PhotoExportSelection, PhotoExportOptions)?
    #if os(iOS)
    @State private var showsUserGuide = false
    @State private var showsPrivacyPolicy = false
    #endif
    @Bindable private var model: WorkbenchModel
    private let importAction: () -> Void
    private let exportAction: ((PhotoExportSelection, PhotoExportOptions) -> Void)?
    private var activeScheme: ColorScheme { model.theme.colorScheme ?? colorScheme }
    private var palette: StudioPalette { StudioPalette(scheme: activeScheme) }
    private var panelColor: Color { palette.panel }
    private var toolbarColor: Color { palette.toolbar }
    private var accent: Color { palette.accent }
    // 右侧面板使用固定宽度，窗口变化由中间画布吸收。
    private let inspectorWidth: CGFloat = 330

    /// 跨模块创建工作台时隐藏具体视图类型，避免 App 的增量构建沿用旧的状态布局。
    public static func make(model: WorkbenchModel, importAction: @escaping () -> Void,
                            exportAction: ((PhotoExportSelection, PhotoExportOptions) -> Void)? = nil) -> some View {
        WorkbenchView(model: model, importAction: importAction, exportAction: exportAction)
    }

    public init(model: WorkbenchModel, importAction: @escaping () -> Void,
                exportAction: ((PhotoExportSelection, PhotoExportOptions) -> Void)? = nil) {
        self.model = model; self.importAction = importAction
        self.exportAction = exportAction
    }
    public var body: some View {
        GeometryReader { layout in workspace(size: layout.size) }
        .background(panelColor).tint(accent)
        .font(.system(size: 12))
        .sheet(item: $model.exportSelection, onDismiss: {
            guard let (selection, options) = pendingExport else { return }
            pendingExport = nil
            exportAction?(selection, options)
        }) { selection in
            PhotoExportSheet(model: model, selection: selection) { options in
                model.exportOptions = options
                pendingExport = (selection, options)
                model.exportSelection = nil
            }
        }
        .sheet(isPresented: $model.showsDevices) {
            DeviceManagerView(model: model)
        }
        .sheet(isPresented: $showsCameraCard) {
            CameraCardView(model: model)
        }
        #if os(iOS)
        .sheet(isPresented: $showsUserGuide) {
            StudioUserGuideView(language: l, theme: model.theme)
        }
        .sheet(isPresented: $showsPrivacyPolicy) {
            NavigationStack {
                StudioPrivacyPolicyView(language: l)
                    .navigationTitle(l.text("隐私政策"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(l.text("完成")) { showsPrivacyPolicy = false }
                        }
                    }
            }
        }
        #endif
        .preferredColorScheme(model.theme.colorScheme)
        .environment(\.colorScheme, activeScheme)
        .environment(\.studioLanguage, l)
        .environment(\.locale, l.locale)
        .navigationTitle("CameraStudio")
        .task { await model.start() }
        .onChange(of: model.selectedID) { _, _ in zoom = 1; displayedScale = nil; libraryMode = false }
        .onChange(of: model.tool) { _, _ in libraryMode = false }
        .alert(l.text("操作未完成"), isPresented: Binding(get: { model.errorMessage != nil && !model.showsDevices }, set: { if !$0 { model.errorMessage = nil } })) {
            Button(l.text("好")) { model.errorMessage = nil }
        } message: { Text(l.message(model.errorMessage ?? "")) }
    }

    private func workspace(size: CGSize) -> some View {
        let compact = size.width < 700
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                if !compact {
                    toolRail.frame(width: 52)
                    Divider()
                    if model.showLibrary && size.width >= 1100 {
                        librarySidebar.frame(width: 210)
                        Divider()
                    }
                }
                editorArea
                if !compact && model.showInspector && model.tool != .crop {
                    Divider()
                    inspectorDock(compact: false).frame(width: inspectorWidth)
                }
            }.frame(maxHeight: .infinity)
            // 窄屏在画布下保留滚动工具区，使用取样和画笔时仍可直接操作照片。
            if compact && showsCompactInspector && canShowCompactInspector && !libraryMode {
                Divider()
                inspectorDock(compact: true).frame(height: min(360, size.height * 0.45))
            }
            if model.showFilmstrip && (!compact || !showsCompactInspector || libraryMode) && size.height >= 540 {
                Divider()
                filmstrip
            }
            Divider()
            if compact { compactFooter } else { footer }
        }
    }

    private var editorArea: some View {
        VStack(spacing: 0) {
            documentTabs
            Divider()
            if libraryMode { libraryGrid } else {
                if model.tool == .crop { cropToolbar } else { canvasTools }
                Divider()
                EditorCanvas(image: model.preview, isLoading: model.isRendering,
                             showsRulers: model.showRulers, imagePixelSize: model.previewPixelSize,
                             previewsRetouchBrushSize: adjustsRetouchBrushSize,
                             open: importAction, zoom: $zoom, displayedScale: $displayedScale, model: model)
                    .id(model.selectedID)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var librarySidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionCaption(l.text("导航器"), symbol: "viewfinder")
            ZStack {
                palette.canvas
                if let preview = model.preview {
                    Image(decorative: preview, scale: 1).resizable().scaledToFit().padding(8)
                } else { Image(systemName: "photo").font(.largeTitle).foregroundStyle(.tertiary) }
            }.frame(height: 148).padding(.horizontal, 10)
            Divider()
            sectionCaption(l.text("图库"), symbol: "photo.stack")
            Button { libraryMode = true } label: {
                HStack { Label(l.text("全部照片"), systemImage: "square.grid.2x2"); Spacer(); Text("\(model.assets.count)").foregroundStyle(.secondary) }
                    .padding(10).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
            }.buttonStyle(.plain).padding(.horizontal, 10)
            Spacer()
            if let asset = model.selectedAsset {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text(asset.originalName).fontWeight(.medium).lineLimit(2)
                    Text(l.format("原图 · %@ × %@", String(asset.width), String(asset.height))).foregroundStyle(.secondary)
                    Text(l.format("%@ 导入", asset.importedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(l.locale)))).foregroundStyle(.secondary)
                }.font(.caption).padding(14)
            }
            Button(l.text("打开本地图片…"), action: importAction).frame(maxWidth: .infinity).padding(12)
        }.background(panelColor)
    }

    private var documentTabs: some View {
        HStack(spacing: 0) {
            scrollingDocumentTabs
            if libraryMode {
                Button(l.text("相机照片"), systemImage: "sdcard", action: openCameraCard)
                    .buttonStyle(.borderless)
                    .labelStyle(.titleAndIcon)
                    .fixedSize()
                    .padding(.horizontal, 12)
            }
            if !model.openDocumentIDs.isEmpty {
                railButton("关闭所有照片", icon: "xmark.square", action: model.closeAllDocuments)
                    .padding(.trailing, 6)
            }
        }
        .frame(height: 38)
        .background(palette.canvas)
    }

    private func openCameraCard() {
        // 已连接时直接打开存储卡，目录准备期间由相机照片界面显示读取状态。
        if model.cameraState == .connected { showsCameraCard = true }
        else { model.showsDevices = true }
    }

    private var scrollingDocumentTabs: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    if libraryMode {
                        Label(l.text("图库"), systemImage: "square.grid.2x2")
                            .padding(.horizontal, 12).frame(height: 34)
                            .background(panelColor, in: UnevenRoundedRectangle(topLeadingRadius: 5, topTrailingRadius: 5))
                    }
                    ForEach(model.openDocumentIDs, id: \.self) { id in
                        if let asset = model.assets.first(where: { $0.id == id }) {
                            documentTab(asset).id(id)
                        }
                    }
                    if model.openDocumentIDs.isEmpty && !libraryMode {
                        Text(l.text("尚未打开照片")).foregroundStyle(.secondary).padding(.horizontal, 12)
                    }
                }.padding(.horizontal, 5).padding(.top, 4)
                .frame(minHeight: 38, alignment: .bottom)
            }
            .scrollIndicators(.hidden)
            .onChange(of: model.selectedID) { _, id in
                if let id { reader.scrollTo(id) }
            }
        }
    }

    private func documentTab(_ asset: PhotoAsset) -> some View {
        let active = model.selectedID == asset.id && !libraryMode
        return HStack(spacing: 7) {
            Button {
                model.select(asset)
                libraryMode = false
            } label: {
                Label(asset.originalName, systemImage: "photo")
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1)
                    .frame(maxWidth: 210)
            }.help(asset.originalName)

            Button { model.closeDocument(asset.id) } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .semibold))
                    .frame(width: 20, height: 20)
            }
            .help(l.text("关闭照片标签"))
            .accessibilityLabel(l.format("关闭 %@", asset.originalName))
        }
        .buttonStyle(.plain)
        .padding(.leading, 10).padding(.trailing, 5)
        .frame(height: 34)
        .foregroundStyle(active ? Color.primary : .secondary)
        .background(active ? panelColor : panelColor.opacity(0.6),
                    in: UnevenRoundedRectangle(topLeadingRadius: 5, topTrailingRadius: 5))
        .overlay(alignment: .top) {
            if active { Capsule().fill(accent).frame(width: 20, height: 2).allowsHitTesting(false) }
        }
    }

    private var zoomControls: some View {
        let smaller = CanvasZoom.step(from: zoom, increasing: false)
        let larger = CanvasZoom.step(from: zoom, increasing: true)
        return HStack(spacing: 2) {
            railButton("缩小照片", icon: "minus.magnifyingglass") {
                if let smaller { zoom = smaller }
            }.disabled(smaller == nil)
            Text(displayedScale.map { Double($0).formatted(.percent.precision(.fractionLength(0...1)).locale(l.locale)) } ?? "—")
                .font(.caption.monospacedDigit()).frame(minWidth: 47)
                .accessibilityLabel(l.text("缩放比例"))
                .accessibilityValue(displayedScale.map { Double($0).formatted(.percent.locale(l.locale)) } ?? "—")
            railButton("放大照片", icon: "plus.magnifyingglass") {
                if let larger { zoom = larger }
            }.disabled(larger == nil)
            railButton("适合窗口", icon: "arrow.up.left.and.arrow.down.right") { zoom = 1 }
                .disabled(zoom == 1)
        }
        .disabled(model.preview == nil || model.canvasInput != nil)
    }

    private var canvasTools: some View {
        HStack(spacing: 8) {
            zoomControls
            Divider().frame(height: 17)
            railButton("裁剪", icon: "crop") { model.tool = .crop }
                .disabled(!model.hasLoadedEdits)
            railButton("原图对比", icon: "rectangle.split.2x1", active: model.showsOriginal) {
                model.toggleOriginal()
            }.disabled(!model.canCompareOriginal)
            if model.showsOriginal {
                Text(l.text("原图")).font(.caption.weight(.semibold)).foregroundStyle(accent)
            }
            Spacer(minLength: 4)
            if let size = model.previewPixelSize {
                Text("\(Int(size.width)) × \(Int(size.height)) px")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .controlSize(.small).padding(.horizontal, 12).frame(height: 42)
        .background(toolbarColor)
    }

    private func inspectorDock(compact: Bool) -> some View {
        VStack(spacing: 0) {
            if model.tool == .info {
                HStack {
                    if compact { InspectorToolPicker(model: model) }
                    else { Label(l.text("照片信息"), systemImage: "info.circle").fontWeight(.semibold) }
                    Spacer()
                }.padding(.horizontal, 12).frame(height: 38)
                Divider()
                metadataInformation.padding(.top, 12)
            } else {
                PhotoInspector(model: model, showsToolPicker: compact) { adjustsRetouchBrushSize = $0 }
                    .id(model.selectedID)
            }
        }
        .frame(maxHeight: .infinity)
        .background(panelColor)
    }

    private var cropToolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { cropTools; Spacer(minLength: 8); cropActions }
            VStack(alignment: .leading, spacing: 4) {
                cropTools
                HStack { Spacer(); cropActions }
            }
        }
        .controlSize(.small).padding(.horizontal, 10).padding(.vertical, 6).background(toolbarColor)
    }

    private var cropTools: some View {
        HStack(spacing: 10) {
            Menu(l.text("比例")) {
                Button(l.text("完整画面")) { model.selectCropAspect(nil) }
                Button("1:1") { model.selectCropAspect(1) }
                Button("3:2") { model.selectCropAspect(1.5) }
                Button("2:3") { model.selectCropAspect(2.0 / 3) }
                Button("4:3") { model.selectCropAspect(4.0 / 3) }
                Button("16:9") { model.selectCropAspect(16.0 / 9) }
            }.fixedSize().menuStyle(.borderlessButton)
            railButton("顺时针旋转 90°", icon: "rotate.right") { model.rotateCrop() }
            railButton("水平翻转", icon: "arrow.left.and.right.righttriangle.left.righttriangle.right") { model.flipCrop() }
            HStack(spacing: 5) {
                Image(systemName: "level")
                Slider(value: Binding(get: { model.draftCrop.angle }, set: model.straightenCrop), in: -20...20, step: 0.1)
                    .frame(width: 84)
                    .accessibilityLabel(l.text("拉直"))
                Button(model.draftCrop.angle.formatted(.number.precision(.fractionLength(1)).locale(l.locale)) + "°") {
                    model.straightenCrop(0)
                }
                .buttonStyle(.borderless).monospacedDigit().frame(width: 45)
                .help(l.text("重置拉直角度"))
            }
        }
    }

    private var cropActions: some View {
        HStack(spacing: 8) {
            Button(l.text("取消")) { model.finishCrop(apply: false) }.keyboardShortcut(.escape, modifiers: [])
            Button(l.text("应用")) { model.finishCrop(apply: true) }.keyboardShortcut(.return, modifiers: [])
                .buttonStyle(.borderedProminent)
        }.fixedSize()
    }

    private var toolRail: some View {
        VStack(spacing: 6) {
            railButton("打开图片…", icon: "folder", action: importAction)
            railButton(libraryMode ? "查看照片" : "图库", icon: "square.grid.2x2", active: libraryMode) {
                libraryMode.toggle()
            }
            Divider().padding(.horizontal, 8).padding(.vertical, 4)
            ForEach(WorkbenchModel.Tool.allCases.filter { $0 != .crop }, id: \.self) { tool in
                railButton(tool.title, icon: tool.icon, active: model.tool == tool && model.showInspector && !libraryMode) {
                    model.tool = tool
                    model.showInspector = true
                    libraryMode = false
                }.disabled(tool.requiresPhoto && !model.hasLoadedEdits)
            }
            Spacer()
            railButton("显示工具面板", icon: "sidebar.right", active: model.showInspector) {
                model.showInspector.toggle()
            }
            Menu { viewOptions(compact: false) } label: {
                Image(systemName: "ellipsis").frame(width: 32, height: 32)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden)
                .fixedSize().help(l.text("视图选项")).accessibilityLabel(l.text("视图选项"))
        }
        .padding(.vertical, 8)
        .frame(maxHeight: .infinity)
        .background(panelColor)
    }

    @ViewBuilder private func viewOptions(compact: Bool) -> some View {
        Toggle(l.text("显示标尺"), isOn: $model.showRulers)
        if !compact { Toggle(l.text("左侧图库"), isOn: $model.showLibrary) }
        Toggle(l.text("底部胶片条"), isOn: $model.showFilmstrip)
        themePicker(model: model)
        languagePicker(model: model)
        #if os(iOS)
        Button(l.text("使用指南"), systemImage: "book.closed") { showsUserGuide = true }
        Button(l.text("隐私政策"), systemImage: "hand.raised") { showsPrivacyPolicy = true }
        #endif
    }

    private var compactFooter: some View {
        HStack(spacing: 0) {
            compactButton("打开图片…", icon: "folder", action: importAction)
            compactButton("图库", icon: "square.grid.2x2", active: libraryMode) { libraryMode.toggle() }
            compactButton("设备管理", icon: "camera") { model.showsDevices = true }
                .accessibilityValue(l.text(model.cameraState.title))
            compactButton("显示工具面板", icon: "slider.horizontal.3", active: showsCompactInspector && !libraryMode && canShowCompactInspector) {
                if libraryMode { libraryMode = false; showsCompactInspector = true }
                else { showsCompactInspector.toggle() }
            }.disabled(!canShowCompactInspector)
            if exportAction != nil {
                compactButton("导出照片…", icon: "square.and.arrow.up") { model.requestExport() }
                    .disabled(!model.canExport)
            }
            Menu {
                if model.tool != .crop {
                    Button(l.text("预设"), systemImage: "square.stack") {
                        model.tool = .presets
                        libraryMode = false
                        showsCompactInspector = true
                    }
                }
                Button(l.text("上一张"), systemImage: "chevron.left") { model.selectAdjacent(-1) }
                    .disabled(model.assets.isEmpty)
                Button(l.text("下一张"), systemImage: "chevron.right") { model.selectAdjacent(1) }
                    .disabled(model.assets.isEmpty)
                Divider()
                viewOptions(compact: true)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
            }.accessibilityLabel(l.text("视图选项"))
        }
        .font(.system(size: 17, weight: .medium)).buttonStyle(.plain)
        .padding(.horizontal, 4).background(toolbarColor)
    }

    private var canShowCompactInspector: Bool {
        model.tool != .crop && (model.selectedID != nil || model.tool == .presets)
    }

    private func compactButton(_ title: String, icon: String, active: Bool = false,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(active ? Color.primary.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .accessibilityLabel(l.text(title))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func railButton(_ title: String, icon: String, active: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 32, height: 32)
                .foregroundStyle(active ? accent : .primary)
                .background(active ? accent.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain)
            .help(l.text(title))
            .accessibilityLabel(l.text(title))
            .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var libraryGrid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 14) {
                ForEach(model.assets) { asset in
                    Button { model.select(asset); libraryMode = false } label: {
                        VStack(spacing: 8) {
                            AssetThumbnail(model: model, asset: asset).frame(height: 120)
                            Text(asset.originalName).font(.caption).lineLimit(1)
                        }.padding(8).background(Color.primary.opacity(model.selectedID == asset.id ? 0.16 : 0.05),
                                                in: RoundedRectangle(cornerRadius: 5))
                    }.buttonStyle(.plain)
                }
            }.padding(18)
            if model.assets.isEmpty { Button(l.text("打开本地图片…"), action: importAction).padding(40) }
        }.background(palette.canvas)
    }

    private var filmstrip: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(model.assets) { asset in
                        Button { model.select(asset); libraryMode = false } label: {
                            VStack(spacing: 4) {
                                AssetThumbnail(model: model, asset: asset).frame(width: 108, height: 70)
                                Text(asset.originalName).font(.system(size: 9)).lineLimit(1).frame(width: 108)
                            }.padding(5)
                                .background(Color.primary.opacity(model.selectedID == asset.id ? 0.14 : 0.035))
                                .overlay(RoundedRectangle(cornerRadius: 3).stroke(model.selectedID == asset.id ? accent : .clear, lineWidth: 2))
                        }.buttonStyle(.plain).id(asset.id)
                    }
                }.padding(.horizontal, 14).padding(.vertical, 10)
            }.frame(height: 110).background(palette.plot)
                .onChange(of: model.selectedID) { _, id in if let id { withAnimation { reader.scrollTo(id, anchor: .center) } } }
        }
    }
    private var footer: some View {
        HStack(spacing: 16) {
            Button { model.showsDevices = true } label: {
                HStack(spacing: 6) {
                    Label(l.text("设备管理"), systemImage: "camera")
                    Text(l.text(model.cameraState.title))
                        .foregroundStyle(.secondary).lineLimit(1)
                }.padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
            }.buttonStyle(.plain)
                .accessibilityValue(l.text(model.cameraState.title))
            if model.isImporting { ProgressView().controlSize(.small) }
            Button { model.showLibrary.toggle() } label: { Image(systemName: "sidebar.left") }.help(l.text("显示/隐藏左侧图库（宽窗口）"))
            Button { model.showFilmstrip.toggle() } label: { Image(systemName: "rectangle.bottomthird.inset.filled") }.help(l.text("显示/隐藏胶片条"))
            Text(l.format("%@ 张照片", model.assets.count.formatted(.number.locale(l.locale)))).foregroundStyle(.secondary)
            Spacer()
            Button { model.selectAdjacent(-1) } label: { Image(systemName: "chevron.left") }.help(l.text("上一张")).disabled(model.assets.isEmpty)
            Button { model.selectAdjacent(1) } label: { Image(systemName: "chevron.right") }.help(l.text("下一张")).disabled(model.assets.isEmpty)
            if exportAction != nil {
                Button { model.requestExport() } label: {
                    Label(l.text(model.isExporting ? "导出中…" : "导出照片…"), systemImage: "square.and.arrow.up")
                }.disabled(!model.canExport)
            }
        }.buttonStyle(.borderless).font(.system(size: 11)).padding(.horizontal, 12).frame(height: 34)
    }
    private func sectionCaption(_ title: String, symbol: String) -> some View {
        HStack { Image(systemName: symbol).foregroundStyle(.secondary); Text(title).fontWeight(.medium); Spacer() }
            .padding(.horizontal, 14).frame(height: 34)
    }
    private var metadataInformation: some View {
        VStack(spacing: 0) {
            TextField(l.text("搜索字段或值"), text: $metadataSearch).textFieldStyle(.roundedBorder).padding(.horizontal)
            if let asset = model.selectedAsset {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        Text(asset.originalName).font(.headline).textSelection(.enabled)
                        ForEach(asset.metadata?.sections ?? []) { section in
                            let fields = section.fields.filter {
                                metadataSearch.isEmpty || l.text($0.title).localizedCaseInsensitiveContains(metadataSearch) || $0.title.localizedCaseInsensitiveContains(metadataSearch)
                                || $0.key.localizedCaseInsensitiveContains(metadataSearch)
                                || l.metadataValue($0.value, key: $0.key).localizedCaseInsensitiveContains(metadataSearch)
                            }
                            if !fields.isEmpty {
                                Text(l.text(section.name)).font(.subheadline.bold())
                                ForEach(fields) { field in
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(l.text(field.title)).font(.caption).foregroundStyle(.secondary)
                                        Text(l.metadataValue(field.value, key: field.key)).font(.callout).textSelection(.enabled)
                                    }.help(field.key)
                                }
                                Divider()
                            }
                        }
                        if asset.metadata?.sections.isEmpty != false {
                            Text(l.text("没有可读取的元数据")).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding()
                }
            } else {
                ContentUnavailableView(l.text("未选择照片"), systemImage: "info.circle")
            }
        }
    }

}

private struct AssetThumbnail: View {
    let model: WorkbenchModel
    let asset: PhotoAsset
    @State private var image: CGImage?
    var body: some View {
        ZStack {
            Color.primary.opacity(0.06)
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit().padding(3) }
            else { Image(systemName: "photo").foregroundStyle(.tertiary) }
        }
        .task(id: asset.id) {
            let loaded = await model.thumbnail(for: asset)
            guard !Task.isCancelled else { return }; image = loaded
        }
        .onDisappear { image = nil }
    }
}
