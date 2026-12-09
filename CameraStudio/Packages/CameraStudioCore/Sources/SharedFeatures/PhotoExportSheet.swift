import SwiftUI
import SharedContracts

struct PhotoExportSheet: View {
    private struct PreviewRequest: Hashable {
        let banner: CaptureBannerOptions?
        let sample: String
    }

    private struct Preview {
        let request: PreviewRequest
        let image: CGImage
        let hasBannerContent: Bool
    }

    @Environment(\.studioLanguage) private var l
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    let model: WorkbenchModel
    let selection: PhotoExportSelection
    let confirm: (PhotoExportOptions) -> Void
    @State private var options: PhotoExportOptions
    @State private var includesBanner: Bool
    @State private var banner: CaptureBannerOptions
    @State private var showsFields = false
    @State private var preview: Preview?
    @State private var previewError: String?
    private var request: PreviewRequest {
        PreviewRequest(banner: includesBanner ? banner : nil, sample: l.text("拍摄信息横幅示意"))
    }

    init(model: WorkbenchModel, selection: PhotoExportSelection, confirm: @escaping (PhotoExportOptions) -> Void) {
        self.model = model
        self.selection = selection
        self.confirm = confirm
        var initial = model.exportOptions
        if !model.exportFormats.contains(initial.format), let format = model.exportFormats.first { initial.format = format }
        _options = State(initialValue: initial)
        _includesBanner = State(initialValue: initial.banner != nil)
        _banner = State(initialValue: initial.banner ?? CaptureBannerOptions())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(l.text("导出照片…")).font(.headline)
                Text(selection.asset.originalName).foregroundStyle(.secondary).lineLimit(1)
            }
            #if os(iOS)
            if horizontalSizeClass == .compact || verticalSizeClass == .compact {
                // 手机横屏和小屏幕优先保留保存按钮，扩展配置时只滚动内容区。
                ScrollView { previewAndSettings }
            } else { previewAndSettings }
            #else
            previewAndSettings
            #endif
            Divider()
            HStack {
                Spacer()
                Button(l.text("取消"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(l.text("导出")) {
                    options.banner = includesBanner ? banner : nil
                    confirm(options)
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .background(StudioPalette(scheme: scheme).panel)
        #if os(macOS)
        .frame(width: 705)
        #endif
        .task(id: request) {
            let pending = request
            previewError = nil
            do {
                try await Task.sleep(for: .milliseconds(75))
                let result = try await model.exportPreview(for: selection, banner: pending.banner, emptyBannerText: pending.sample)
                try Task.checkCancellation()
                preview = Preview(request: pending, image: result.0, hasBannerContent: result.1)
            } catch {
                guard !Task.isCancelled else { return }
                previewError = error.localizedDescription
            }
        }
    }

    private var previewAndSettings: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 20) {
                imagePreview(compact: false).frame(width: 320)
                settings.frame(width: 305)
            }
            VStack(spacing: 12) {
                imagePreview(compact: true)
                settings
            }
        }
    }

    private func imagePreview(compact: Bool) -> some View {
        let refreshing = preview?.request != request && previewError == nil
        return VStack(alignment: .leading, spacing: 8) {
            Text(l.text(includesBanner ? "横幅预览" : "导出预览"))
                .font(.subheadline.weight(.semibold))
            ZStack {
                StudioPalette(scheme: scheme).canvas
                if let preview {
                    Image(decorative: preview.image, scale: 1).resizable().scaledToFit().padding(8)
                }
            }
            .frame(minHeight: compact ? 100 : 170, idealHeight: compact ? 165 : 265, maxHeight: compact ? 200 : 320)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: preview == nil ? .center : .topTrailing) {
                if refreshing {
                    ProgressView().controlSize(.small)
                        .padding(6).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5)).padding(6)
                }
            }
            .accessibilityLabel(l.text(includesBanner ? "横幅预览" : "导出预览"))
            if let previewError {
                Text(l.message(previewError)).foregroundStyle(.secondary)
            } else if includesBanner, preview?.request == request, preview?.hasBannerContent == false {
                Text(l.text("当前为示意预览。填写自定义标题即可生成横幅。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker(l.text("文件格式"), selection: $options.format) {
                ForEach(model.exportFormats) { Text(verbatim: $0.rawValue).tag($0) }
            }
            if options.format.supportsQuality {
                HStack {
                    Text(l.text("图像质量"))
                    Slider(value: $options.quality, in: 0.1...1)
                        .accessibilityLabel(l.text("图像质量"))
                    Text(options.quality.formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit().fixedSize()
                }
            }
            Picker(l.text("元数据"), selection: $options.metadataPolicy) {
                ForEach(ExportMetadataPolicy.allCases) { Text(l.text($0.title)).tag($0) }
            }
            Divider()
            Toggle(l.text("添加拍摄信息横幅"), isOn: $includesBanner)
            if includesBanner {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(l.text("横幅样式")).font(.caption).foregroundStyle(.secondary)
                        Picker(l.text("横幅样式"), selection: $banner.style) {
                            Text(l.text("浅色")).tag(CaptureBannerOptions.Style.light)
                            Text(l.text("深色")).tag(CaptureBannerOptions.Style.dark)
                            Text(l.text("极简")).tag(CaptureBannerOptions.Style.minimal)
                        }.labelsHidden()
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(l.text("横幅位置")).font(.caption).foregroundStyle(.secondary)
                        Picker(l.text("横幅位置"), selection: $banner.position) {
                            Text(l.text("顶部")).tag(CaptureBannerOptions.Position.top)
                            Text(l.text("底部")).tag(CaptureBannerOptions.Position.bottom)
                        }.labelsHidden()
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                TextField(l.text("自定义标题（可选）"), text: $banner.title)
                    .textFieldStyle(.roundedBorder)
                Button(l.text("显示字段"), systemImage: "checklist") { showsFields.toggle() }
                    .popover(isPresented: $showsFields) {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle(l.text("相机型号"), isOn: $banner.showsCamera)
                            Toggle(l.text("镜头型号"), isOn: $banner.showsLens)
                            Toggle(l.text("曝光参数"), isOn: $banner.showsExposure)
                            Toggle(l.text("拍摄日期"), isOn: $banner.showsDate)
                        }
                        .padding(14).frame(minWidth: 185, alignment: .leading)
                        .presentationCompactAdaptation(.popover)
                    }
                if options.metadataPolicy == .strip {
                    Text(l.text("横幅文字仍会写入图像")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }.pickerStyle(.menu)
    }
}
