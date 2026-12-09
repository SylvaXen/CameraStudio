import SwiftUI
import SharedContracts

/// 使用系统 View 菜单分组，让菜单和画布共享同一份可观察视图状态。
public struct WorkbenchCommands: Commands {
    private var l: StudioLanguage { model.language }
    @Bindable private var model: WorkbenchModel
    public init(model: WorkbenchModel) { self.model = model }
    public var body: some Commands {
        CommandGroup(after: .sidebar) {
            Divider()
            Toggle(l.text("显示工具面板"), isOn: $model.showInspector)
                .keyboardShortcut("i", modifiers: [.command, .option])
            Toggle(l.text("显示标尺"), isOn: $model.showRulers)
                .keyboardShortcut("r", modifiers: .command)
            Toggle(l.text("显示左侧图库"), isOn: $model.showLibrary)
            Toggle(l.text("显示底部胶片条"), isOn: $model.showFilmstrip)
            Button(l.text(model.tool == .crop ? "取消裁剪" : "画布裁剪")) {
                if model.tool == .crop { model.finishCrop(apply: false) } else { model.tool = .crop }
            }.keyboardShortcut("r", modifiers: []).disabled(!model.hasLoadedEdits)
            Button(l.text(model.showsOriginal ? "查看调整结果" : "原图对比")) { model.toggleOriginal() }
                .disabled(!model.canCompareOriginal)
            Button(l.text("设备管理")) { model.showsDevices = true }
            themePicker(model: model)
            Menu(l.text("语言")) { languagePicker(model: model).labelsHidden() }
        }
        CommandGroup(replacing: .undoRedo) {
            Button(l.text("撤销照片调整")) { model.undo() }
                .keyboardShortcut("z", modifiers: .command).disabled(!model.canUndo)
            Button(l.text("重做照片调整")) { model.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo)
        }
    }
}
