import SharedContracts
import SwiftUI
import UniformTypeIdentifiers

private struct PhotoPresetDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let preset: PhotoStylePreset

    init(preset: PhotoStylePreset) { self.preset = preset }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw StudioError.invalidPreset }
        preset = try PhotoStylePreset.decodeFile(data)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try preset.encodedFile())
    }

    var filename: String {
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\"))
        let safe = preset.name.components(separatedBy: forbidden).joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return safe.isEmpty ? "CameraStudio Preset" : safe
    }
}

struct PhotoPresetsPanel: View {
    @Environment(\.studioLanguage) private var l
    let model: WorkbenchModel

    private enum Tab: String, CaseIterable {
        case builtIn = "内置", custom = "自定义"
    }

    @State private var tab = Tab.builtIn
    @State private var presetName = ""
    @State private var editingPresetID: UUID?
    @State private var showsImporter = false
    @State private var showsExporter = false
    @State private var exportDocument: PhotoPresetDocument?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(l.text("预设"), selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { tab in
                    Text(l.text(tab.rawValue)).tag(tab)
                }
            }.pickerStyle(.segmented).labelsHidden()

            switch tab {
            case .builtIn: builtInPanel.disabled(!model.hasLoadedEdits)
            case .custom: customPanel
            }
        }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.json], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await model.importStylePresets(urls) }
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .fileExporter(isPresented: $showsExporter, document: exportDocument, contentType: .json,
                      defaultFilename: exportDocument?.filename) { result in
            exportDocument = nil
            if case .failure(let error) = result { model.errorMessage = error.localizedDescription }
        }
    }

    private var builtInPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
                ForEach(StudioPreset.allCases, id: \.self) { preset in
                    Button {
                        model.change { $0.preset = $0.preset == preset ? nil : preset }
                    } label: {
                        PresetTile(model: model, preset: preset, active: model.edits.preset == preset)
                    }.buttonStyle(.plain)
                }
            }
            if model.edits.preset != nil {
                strength
                Button(l.text("清除预设")) { model.change { $0.preset = nil } }
            }
        }
    }

    private var customPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(l.text("导入预设…"), systemImage: "square.and.arrow.down") { showsImporter = true }
                .disabled(model.isUpdatingStylePresets)
            ForEach(model.stylePresets.reversed()) { preset in
                HStack(spacing: 6) {
                    Button {
                        model.applyStylePreset(preset)
                        editingPresetID = preset.id
                        presetName = preset.name
                    } label: {
                        Label(preset.name, systemImage: "slider.horizontal.3")
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.hasLoadedEdits || model.isUpdatingStylePresets)
                    .accessibilityAddTraits(editingPresetID == preset.id ? .isSelected : [])

                    Button {
                        exportDocument = PhotoPresetDocument(preset: preset)
                        showsExporter = true
                    } label: {
                        Image(systemName: "square.and.arrow.up").frame(width: 32, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(l.text("导出预设…"))
                    .accessibilityLabel(l.format("导出预设 %@", preset.name))
                }
                .padding(.horizontal, 6)
                .background(Color.primary.opacity(editingPresetID == preset.id ? 0.13 : 0.05),
                            in: RoundedRectangle(cornerRadius: 6))
            }

            if model.hasLoadedEdits {
                presetEditor
            } else {
                Text(l.text("打开照片后可调整和应用预设")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var presetEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(l.text("预设名称"), text: $presetName).textFieldStyle(.roundedBorder)
            HStack {
                Button(l.text(editingPresetID == nil ? "保存预设" : "更新预设")) { save(replacing: editingPresetID) }
                    .buttonStyle(.borderedProminent)
                if editingPresetID != nil {
                    Button(l.text("另存为预设")) { save(replacing: nil) }
                }
            }.disabled(!canSave)

            EditGroup("基础风格", icon: "square.stack", open: true) {
                Picker(l.text("基础风格"), selection: binding(\.preset)) {
                    Text(l.text("无")).tag(nil as StudioPreset?)
                    ForEach(StudioPreset.allCases, id: \.self) { preset in
                        Text(l.text(preset.title)).tag(Optional(preset))
                    }
                }
                if model.edits.preset != nil { strength }
                Picker(l.text("配置文件"), selection: binding(\.profile)) {
                    ForEach(PhotoProfile.allCases, id: \.self) { profile in Text(l.text(profile.title)).tag(profile) }
                }
                Picker(l.text("白平衡"), selection: Binding(get: { model.edits.whiteBalance }, set: model.setWhiteBalance)) {
                    ForEach(WhiteBalance.allCases, id: \.self) { mode in Text(l.text(mode.title)).tag(mode) }
                }
                Toggle(l.text("黑白"), isOn: binding(\.blackWhite))
            }
            EditGroup("影调", icon: "sun.max", open: true) { controls(PhotoStylePreset.toneControls) }
            EditGroup("颜色", icon: "paintpalette") { controls(PhotoStylePreset.colorControls) }
            EditGroup("细节", icon: "magnifyingglass") { controls(PhotoStylePreset.detailControls) }
        }
    }

    private var canSave: Bool {
        let name = presetName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && name.count <= PhotoStylePreset.maximumNameLength && !model.isUpdatingStylePresets
    }

    private func save(replacing id: UUID?) {
        let name = presetName
        Task {
            guard let saved = await model.saveStylePreset(name: name, replacing: id) else { return }
            editingPresetID = saved
        }
    }

    private var strength: some View {
        parameter("强度", value: binding(\.presetAmount), range: 0...100, reset: 100)
    }

    private func controls(_ controls: [PhotoControl]) -> some View {
        ForEach(controls, id: \.self) { control in
            parameter(control.title, value: Binding(get: { model.edits[control] }, set: { value in
                model.change { $0[control] = value }
            }), range: control.range)
        }
    }

    private func parameter(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, reset: Double = 0) -> some View {
        ParameterRow(title: title, value: value, range: range, reset: reset,
                     onEditingChanged: { $0 ? model.beginEdit() : model.finishEdit() })
    }

    private func binding<Value>(_ key: WritableKeyPath<PhotoAdjustments, Value>) -> Binding<Value> {
        Binding(get: { model.edits[keyPath: key] }, set: { value in model.change { $0[keyPath: key] = value } })
    }
}
