import SwiftUI
import UniformTypeIdentifiers
import PhotosUI
import CoreTransferable
import SharedFeatures
import SharedContracts
import Infrastructure
import CameraEngine
import CaptureEngine
import iPadPlatformAdapters

private struct ExportedPhoto: FileDocument {
    static let readableContentTypes: [UTType] = PhotoExportFormat.allCases.map(\.contentType)
    let data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw StudioError.invalidImage }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct PickedPhoto: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { incoming in
            let manager = FileManager.default
            let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(incoming.file.lastPathComponent)
            // 系统选择器的临时文件仅在回调内有效，先保留原格式副本供批量导入。
            do { try manager.copyItem(at: incoming.file, to: url) }
            catch { try? manager.removeItem(at: folder); throw error }
            return PickedPhoto(url: url)
        }
    }
}

@main
struct CameraStudioPadApp: App {
    private let model: WorkbenchModel?
    private let startupError: String?
    @State private var choosingImportSource = false
    @State private var choosingFiles = false
    @State private var choosingPhotos = false
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var choosingExportDestination = false
    @State private var exportedPhoto: ExportedPhoto?
    @State private var exportFormat: PhotoExportFormat = .jpeg
    @State private var exportFilename = ""
    init() {
        do {
            let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true).appendingPathComponent("CameraStudio")
            let repository = try FileAssetRepository(root: root)
            let capture = CaptureService(camera: NikonUSBCameraAdapter(), repository: repository,
                                         temporaryDirectory: root.appendingPathComponent("Temporary/Camera"))
            model = WorkbenchModel(repository: repository, capture: capture)
            startupError = nil
        } catch { model = nil; startupError = error.localizedDescription }
    }
    var body: some Scene {
        WindowGroup {
            if let model {
                WorkbenchView.make(model: model, importAction: { choosingImportSource = true }, exportAction: { selection, options in
                    Task {
                        guard let data = await model.exportData(selection: selection, options: options) else { return }
                        exportFilename = selection.filename
                        exportFormat = options.format
                        exportedPhoto = ExportedPhoto(data: data)
                        choosingExportDestination = true
                    }
                })
                    .confirmationDialog(model.language.text("打开图片…"), isPresented: $choosingImportSource) {
                        Button(model.language.text("从照片图库选择")) { choosingPhotos = true }
                        Button(model.language.text("从文件打开")) { choosingFiles = true }
                        Button(model.language.text("取消"), role: .cancel) {}
                    }
                    .photosPicker(isPresented: $choosingPhotos, selection: $selectedPhotos,
                                  matching: .images, preferredItemEncoding: .current)
                    .onChange(of: selectedPhotos) { _, items in
                        guard !items.isEmpty else { return }
                        selectedPhotos.removeAll()
                        Task { await openPickedPhotos(items, in: model) }
                    }
                    .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.image, .rawImage], allowsMultipleSelection: true) { result in
                        Task {
                            do {
                                let urls = try result.get()
                                await iPadFileAccess.withAccess(urls) { await model.openFiles(urls) }
                            } catch { model.errorMessage = error.localizedDescription }
                        }
                    }
                    .fileExporter(isPresented: $choosingExportDestination, document: exportedPhoto,
                                  contentTypes: [exportFormat.contentType], defaultFilename: exportFilename) { result in
                        exportedPhoto = nil
                        if case .failure(let error) = result { model.errorMessage = error.localizedDescription }
                    } onCancellation: {
                        exportedPhoto = nil
                    }
            } else {
                ContentUnavailableView(StudioLanguage.preference.text("无法打开项目"), systemImage: "exclamationmark.triangle",
                                       description: Text(StudioLanguage.preference.message(startupError ?? "未知错误")))
            }
        }
    }

    private func openPickedPhotos(_ items: [PhotosPickerItem], in model: WorkbenchModel) async {
        var urls: [URL] = []
        var failures: [String] = []
        defer {
            for url in urls { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        }
        for item in items {
            do {
                guard let photo = try await item.loadTransferable(type: PickedPhoto.self) else { throw StudioError.invalidImage }
                urls.append(photo.url)
            } catch { failures.append(error.localizedDescription) }
        }
        if !urls.isEmpty { await model.openFiles(urls) }
        if !failures.isEmpty {
            model.errorMessage = ([model.errorMessage].compactMap { $0 } + failures).joined(separator: "\n")
        }
    }
}
