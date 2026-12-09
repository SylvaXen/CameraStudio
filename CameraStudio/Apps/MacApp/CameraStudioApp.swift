import SwiftUI
import AppKit
import SharedFeatures
import SharedContracts
import Infrastructure
import CameraEngine
import CaptureEngine
import MacPlatformAdapters

/// Composition Root：唯一工作台持有相机和业务服务，页面切换不关闭相机会话。
@MainActor
final class MacCompositionRoot {
    let model: WorkbenchModel
    init() throws {
        var root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
            .appendingPathComponent("CameraStudio", isDirectory: true)
        var language = StudioLanguage.preference
        #if DEBUG
        // 启动冒烟测试使用独立临时项目，绝不向用户图库写入测试图片。
        if let testRoot = ProcessInfo.processInfo.environment["CAMERASTUDIO_TEST_PROJECT_ROOT"] {
            root = URL(fileURLWithPath: testRoot, isDirectory: true)
            if let override = ProcessInfo.processInfo.environment["CAMERASTUDIO_TEST_LANGUAGE"],
               let selected = StudioLanguage(rawValue: override) {
                language = selected
            }
        }
        #endif
        let repository = try FileAssetRepository(root: root)
        let capture = CaptureService(camera: NikonUSBCameraAdapter(), repository: repository,
                                     temporaryDirectory: root.appendingPathComponent("Temporary/Camera"))
        model = WorkbenchModel(repository: repository, capture: capture, language: language)
    }

    func importImages() {
        openFiles(MacFileAccess.chooseImages(title: model.language.text("打开本地图片"), prompt: model.language.text("打开")))
    }
    func openFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task {
            let granted = urls.filter { $0.startAccessingSecurityScopedResource() }
            defer { granted.forEach { $0.stopAccessingSecurityScopedResource() } }
            await model.openFiles(urls)
            #if DEBUG
            if let testRoot = ProcessInfo.processInfo.environment["CAMERASTUDIO_TEST_PROJECT_ROOT"] {
                // 调试冒烟验证系统 View 菜单已注册；生产运行不生成该诊断文件。
                func titles(_ menu: NSMenu, prefix: String = "") -> [String] {
                    menu.items.flatMap { item -> [String] in
                        let path = prefix + "/" + item.title
                        return [path] + (item.submenu.map { titles($0, prefix: path) } ?? [])
                    }
                }
                if let menu = NSApp.mainMenu {
                    let data = try? JSONEncoder().encode(titles(menu))
                    try? data?.write(to: URL(fileURLWithPath: testRoot).appendingPathComponent("menus.json"), options: .atomic)
                }
            }
            #endif
            NSApp.activate(ignoringOtherApps: true)
        }
    }
    func exportImage(_ selection: PhotoExportSelection, _ options: PhotoExportOptions) {
        let filename = selection.filename + "." + options.format.fileExtension
        guard let destination = MacFileAccess.choosePhotoDestination(type: options.format.contentType, filename: filename,
                                                                    title: model.language.text("导出照片…")) else { return }
        Task {
            // 保存面板授予的文件访问需要持续到异步编码和写入结束。
            let hasAccess = destination.startAccessingSecurityScopedResource()
            defer { if hasAccess { destination.stopAccessingSecurityScopedResource() } }
            await model.exportPhoto(to: destination, selection: selection, options: options)
        }
    }
}

/// 单工作台关闭后退出；下一次从 Finder 打开时由 SwiftUI 创建工作台。
@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    var openHandler: (([URL]) -> Void)? {
        didSet {
            guard let openHandler, !pendingURLs.isEmpty else { return }
            let batch = pendingURLs; pendingURLs.removeAll(); openHandler(batch)
        }
    }
    private var pendingURLs: [URL] = []
    // 用 AppKit 接收完整的多文件批次，避免单窗口 onOpenURL 只收到其中一个 URL。
    func application(_ application: NSApplication, open urls: [URL]) {
        if let openHandler { openHandler(urls) } else { pendingURLs.append(contentsOf: urls) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct CameraStudioApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow
    private let composition: Result<MacCompositionRoot, Error>
    private var language: StudioLanguage {
        if case .success(let root) = composition { return root.model.language }
        return StudioLanguage.preference
    }

    init() { composition = Result { try MacCompositionRoot() } }
    var body: some Scene {
        Window("CameraStudio", id: "workbench") {
            switch composition {
            case .success(let root):
                WorkbenchView.make(model: root.model, importAction: root.importImages, exportAction: root.exportImage)
                    .frame(minWidth: 900, minHeight: 640)
                    .onAppear { delegate.openHandler = root.openFiles }
            case .failure(let error):
                ContentUnavailableView(StudioLanguage.preference.text("无法打开项目"), systemImage: "exclamationmark.triangle",
                                       description: Text(StudioLanguage.preference.message(error.localizedDescription)))
            }
        }
        .defaultSize(width: 1440, height: 900)
        .commands {
            if case .success(let root) = composition { WorkbenchCommands(model: root.model) }
            CommandGroup(replacing: .newItem) {
                if case .success(let root) = composition {
                    Button(root.model.language.text("打开本地图片…"), action: root.importImages)
                        .keyboardShortcut("o", modifiers: .command)
                    Button(root.model.language.text("关闭所有照片"), action: root.model.closeAllDocuments)
                        .keyboardShortcut("w", modifiers: [.command, .shift])
                        .disabled(root.model.openDocumentIDs.isEmpty)
                    Button(root.model.language.text("导出照片…"), action: root.model.requestExport)
                        .keyboardShortcut("e", modifiers: [.command, .shift])
                        .disabled(!root.model.canExport)
                }
            }
            CommandGroup(replacing: .help) {
                Button(language.text("使用指南")) { openWindow(id: "user-guide") }
                Button(language.text("隐私政策")) { openWindow(id: "privacy-policy") }
            }
        }
        Window(language.text("使用指南"), id: "user-guide") {
            StudioUserGuideView(language: language, theme: (try? composition.get())?.model.theme ?? .system)
                .frame(minWidth: 680, minHeight: 460)
        }
        .defaultSize(width: 880, height: 620)
        .commandsRemoved()
        Window(language.text("隐私政策"), id: "privacy-policy") {
            StudioPrivacyPolicyView(language: language)
                .frame(minWidth: 400, minHeight: 220)
        }
        .defaultSize(width: 520, height: 290)
        .commandsRemoved()
    }
}
