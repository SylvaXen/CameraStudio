import Foundation
import Observation
import CoreGraphics
import ImageIO
import SharedContracts
import CaptureEngine
import RenderEngine
import ExportEngine

public struct PhotoExportSelection: Identifiable, Sendable {
    public let id = UUID()
    public let asset: PhotoAsset
    public let edits: PhotoAdjustments
    public var filename: String {
        URL(fileURLWithPath: asset.originalName).deletingPathExtension().lastPathComponent + "-edited"
    }
}

@MainActor @Observable
public final class WorkbenchModel {
    enum Tool: String, CaseIterable { case edit, presets, retouch, masks, info, crop }
    enum CanvasInput: Hashable { case color, whiteBalance, focus, retouchSource, retouch, mask, refine, crop }

    var tool: Tool = .edit {
        didSet {
            guard oldValue != tool else { return }
            finishEdit()
            showsOriginal = false
            pendingInput = nil
            showDepth = false
            if tool == .crop { draftCrop = edits.crop }
            if let selectedAsset { schedulePreview(selectedAsset) }
        }
    }
    var pendingInput: CanvasInput?
    var canvasInput: CanvasInput? {
        guard hasLoadedEdits else { return nil }
        if tool == .crop { return .crop }
        if let pendingInput { return pendingInput }
        if tool == .retouch { return .retouch }
        if tool == .masks, let kind = selectedMask?.kind, [.object, .brush, .linear, .radial, .color].contains(kind) { return .mask }
        return nil
    }

    // 局部工具在未裁剪的画幅工作，保证后续裁剪变化不移动已经画好的蒙版。
    var previewUsesFullFrame: Bool { tool == .retouch || tool == .masks || pendingInput != nil || showDepth }
    var showDepth = false { didSet { if oldValue != showDepth, let selectedAsset { schedulePreview(selectedAsset) } } }
    // 校样只改变当前查看方式。SDR 参数随照片保存并用于 JPEG 导出。
    var previewsSDR = false {
        didSet {
            if oldValue != previewsSDR, hasLoadedEdits, let selectedAsset { schedulePreview(selectedAsset) }
        }
    }
    var draftCrop = PhotoCrop()
    private(set) var showsOriginal = false
    var canCompareOriginal: Bool {
        hasLoadedEdits && !previewUsesFullFrame && tool != .crop
    }
    static let brushSizeRange = 1.0...100.0
    static let defaultBrushSize = 25.0
    var brushSize = WorkbenchModel.defaultBrushSize
    var brushFeather = 65.0
    var brushFlow = 100.0
    var eraseBrush = false
    var retouchMode: RetouchMode = .remove
    var detectRetouchObject = false
    var retouchPeopleOnly = false
    var showOverlay = true
    var retouchSource: PhotoPoint?
    var showMaskOverlay = false {
        didSet { if tool == .masks, let selectedAsset, hasLoadedEdits { schedulePreview(selectedAsset) } }
    }
    var selectedMaskID: UUID? { didSet { redrawMaskOverlay() } }
    var selectedMask: PhotoMask? { edits.masks.first { $0.id == selectedMaskID } }
    var hasDepth = false
    private(set) var detectedPortraitFaceCount: Int?
    public private(set) var hasLoadedEdits = false
    private(set) var histogram: [[Double]] = []
    private(set) var record = PhotoAdjustmentRecord()
    var edits: PhotoAdjustments { record.edits }
    private let histogramComputer = PhotoHistogram()
    private struct History {
        var undo: [PhotoAdjustments] = []
        var redo: [PhotoAdjustments] = []
    }
    private var histories: [UUID: History] = [:]
    private var currentHistory = History()
    private var cachedRecords: [UUID: PhotoAdjustmentRecord] = [:]
    private var gestureOriginal: PhotoAdjustments?
    var canUndo: Bool { !currentHistory.undo.isEmpty }
    var canRedo: Bool { !currentHistory.redo.isEmpty }
    private let adjustmentRepository: (any PhotoAdjustmentRepository)?
    private let stylePresetRepository: (any PhotoStylePresetRepository)?
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    public private(set) var assets: [PhotoAsset] = []
    private(set) var stylePresets: [PhotoStylePreset] = []
    private(set) var isUpdatingStylePresets = false
    public private(set) var transfers: [TransferTask] = []
    public private(set) var cameraState: CameraState = .disconnected
    private(set) var cameraCatalogReady = false
    private(set) var cameraCardRevision = 0
    private(set) var cameraName: String?
    var canBrowseCameraCard: Bool { cameraState == .connected && cameraCatalogReady }
    public private(set) var selectedID: UUID?
    public private(set) var openDocumentIDs: [UUID] = []
    public private(set) var preview: CGImage?
    public private(set) var previewPixelSize: CGSize?
    private let thumbnails = ThumbnailStore()
    public var language: StudioLanguage {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: StudioLanguage.preferenceKey) }
    }
    public var theme = StudioTheme.preference {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: StudioTheme.preferenceKey) }
    }
    public var showsDevices = false
    public var exportSelection: PhotoExportSelection?
    var exportOptions = PhotoExportOptions()
    var exportFormats: [PhotoExportFormat] { ImageRenderer.exportFormats }
    public var showInspector = true
    public var showLibrary = false
    public var showFilmstrip = false
    public var showRulers = false
    public var exportMetadataPolicy: ExportMetadataPolicy {
        get { exportOptions.metadataPolicy }
        set { exportOptions.metadataPolicy = newValue }
    }
    public var canExport: Bool { selectedAsset != nil && hasLoadedEdits && !isExporting && !exportFormats.isEmpty }
    public var selectedAsset: PhotoAsset? { assets.first { $0.id == selectedID } }
    public var followsLatest = true
    public var errorMessage: String?
    public private(set) var isImporting = false
    public private(set) var isRendering = false
    public private(set) var isExporting = false
    private let repository: any AssetRepository
    private let renderer: ImageRenderer
    private let presetRenderer = ImageRenderer()
    private let exporter: ExportService
    private let capture: CaptureService
    private struct ImportBatch {
        let urls: [URL]
        let selectOpened: Bool
        let completion: CheckedContinuation<Void, Never>
    }
    @ObservationIgnored private var pendingImports: [ImportBatch] = []
    @ObservationIgnored private var startupTask: Task<Void, Never>?
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    private var requestID = UUID()

    public init(repository: any AssetRepository, capture: CaptureService,
                language: StudioLanguage = .preference) {
        self.language = language
        self.repository = repository; self.capture = capture
        adjustmentRepository = repository as? any PhotoAdjustmentRepository
        stylePresetRepository = repository as? any PhotoStylePresetRepository
        let renderer = ImageRenderer()
        self.renderer = renderer
        exporter = ExportService(renderer: renderer)
    }

    public func start() async {
        // 文件事件可能早于窗口出现；共享同一次初始化，防止恢复列表覆盖新打开的照片。
        if let startupTask { await startupTask.value; return }
        let task = Task { await self.initialize() }
        startupTask = task
        await task.value
    }

    private func initialize() async {
        let stream = await capture.updates()
        observation = Task { [weak self] in
            for await update in stream {
                guard let self, !Task.isCancelled else { break }
                switch update {
                case .camera(let state): self.cameraState = state
                case .catalogReady(let ready):
                    self.cameraCatalogReady = ready
                    self.cameraCardRevision += 1
                case .cardPhotosChanged: self.cameraCardRevision += 1
                case .deviceName(let name): self.cameraName = name
                case .cameraError(let message): self.errorMessage = message
                case .transfers(let tasks): self.transfers = tasks
                case .imported(let asset):
                    if !self.assets.contains(where: { $0.id == asset.id }) { self.assets.append(asset) }
                    if self.followsLatest || self.selectedID == nil { self.select(asset) }
                }
            }
        }
        do {
            assets = try await repository.assets()
            if let asset = assets.last { select(asset) }
        } catch { errorMessage = error.localizedDescription }
        do { stylePresets = try await stylePresetRepository?.photoStylePresets() ?? [] }
        catch { errorMessage = error.localizedDescription }
    }

    public func connect() async {
        await start()
        do { try await capture.start() }
        catch {
            cameraState = .failed
            errorMessage = error.localizedDescription
        }
    }
    public func disconnect() async { await capture.disconnect() }
    public func retry() async { await capture.retryFailed() }
    func importLatestCameraPhoto() async {
        do { try await capture.importLatestPhoto() }
        catch { errorMessage = error.localizedDescription }
    }

    func cameraCardPhotos() async throws -> CameraCardCatalog { try await capture.cardPhotos() }
    func cameraCardThumbnail(id: String, sessionID: UUID) async throws -> Data? {
        try await capture.cardThumbnail(id: id, sessionID: sessionID)
    }
    func importCameraCardPhotos(_ selection: CameraCardSelection) async throws {
        try await capture.importCardPhotos(selection)
    }
    func deleteCameraCardPhotos(_ selection: CameraCardSelection) async throws {
        try await capture.deleteCardPhotos(selection)
    }

    public func importFiles(_ urls: [URL]) async {
        await start()
        await enqueueImport(urls, selectOpened: false)
    }

    /// 显式打开文件总是选中新照片，即使用户之前关闭了“跟随最新照片”。
    /// 本地文件先复制入图库，再从图库读取预览。
    public func openFiles(_ urls: [URL]) async {
        await start()
        await enqueueImport(urls, selectOpened: true)
    }

    private func enqueueImport(_ urls: [URL], selectOpened: Bool) async {
        guard !urls.isEmpty else { return }
        await withCheckedContinuation { continuation in
            pendingImports.append(ImportBatch(urls: urls, selectOpened: selectOpened, completion: continuation))
            guard !isImporting else { return }
            isImporting = true
            Task { await self.drainImports() }
        }
    }

    private func drainImports() async {
        // 连续 Finder 打开事件可靠排队；调用方直到导入结束才释放安全作用域授权。
        defer { isImporting = false }
        while !pendingImports.isEmpty {
            let batch = pendingImports.removeFirst()
            var failures: [String] = []
            var lastImported: PhotoAsset?
            for url in batch.urls {
                do {
                    let asset = try await repository.importFile(at: url, originalName: nil)
                    assets.append(asset)
                    lastImported = asset
                    if followsLatest || selectedID == nil { select(asset) }
                } catch { failures.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
            }
            if batch.selectOpened, let asset = lastImported { select(asset) }
            if !failures.isEmpty { errorMessage = failures.joined(separator: "\n") }
            batch.completion.resume()
        }
    }

    /// 文档标签是本次工作区的导航状态。关闭标签仍可从图库重新打开照片。
    public func closeDocument(_ id: UUID) {
        guard let index = openDocumentIDs.firstIndex(of: id) else { return }
        openDocumentIDs.remove(at: index)
        guard selectedID == id else { return }
        if !openDocumentIDs.isEmpty {
            let neighborID = openDocumentIDs[min(index, openDocumentIDs.count - 1)]
            if let neighbor = assets.first(where: { $0.id == neighborID }) {
                select(neighbor)
                return
            }
        }
        clearSelection()
    }

    /// 一次关闭当前工作区的全部标签，避免逐个切换时启动无用的预览渲染。
    public func closeAllDocuments() {
        guard !openDocumentIDs.isEmpty else { return }
        openDocumentIDs.removeAll()
        clearSelection()
    }

    private func clearSelection() {
        finishEdit()
        previewTask?.cancel()
        loadTask?.cancel()
        requestID = UUID()
        selectedID = nil
        if tool == .crop { tool = .edit }
        showsOriginal = false
        showDepth = false
        pendingInput = nil
        retouchSource = nil
        selectedMaskID = nil
        hasLoadedEdits = false
        record = PhotoAdjustmentRecord()
        draftCrop = PhotoCrop()
        currentHistory = History()
        histogram = []
        hasDepth = false
        detectedPortraitFaceCount = nil
        preview = nil
        previewPixelSize = nil
        isRendering = false
    }

    public func select(_ asset: PhotoAsset) {
        if !openDocumentIDs.contains(asset.id) { openDocumentIDs.append(asset.id) }
        guard selectedID != asset.id else { return }
        finishEdit()
        previewTask?.cancel()
        loadTask?.cancel()
        selectedID = asset.id
        showsOriginal = false
        record = PhotoAdjustmentRecord()
        draftCrop = PhotoCrop()
        hasLoadedEdits = false
        histogram = []
        hasDepth = false
        detectedPortraitFaceCount = nil
        retouchSource = nil
        selectedMaskID = nil
        pendingInput = nil
        preview = nil
        previewPixelSize = nil
        isRendering = true
        currentHistory = histories[asset.id] ?? History()
        let editsStore = adjustmentRepository
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let loaded: PhotoAdjustmentRecord
                if let cached = self.cachedRecords[asset.id] { loaded = cached }
                else { loaded = try await editsStore?.loadAdjustments(for: asset.id) ?? PhotoAdjustmentRecord() }
                guard !Task.isCancelled, self.selectedID == asset.id else { return }
                self.record = loaded
                self.draftCrop = loaded.edits.crop
                self.selectedMaskID = loaded.edits.masks.last?.id
                self.hasLoadedEdits = true
                self.schedulePreview(asset)
            } catch {
                guard !Task.isCancelled, self.selectedID == asset.id else { return }
                // 保持损坏文件原样，仍可查看未处理原图。
                self.errorMessage = error.localizedDescription
                self.schedulePreview(asset)
            }
        }
    }

    private func redrawMaskOverlay() {
        if tool == .masks, showMaskOverlay, let selectedAsset, hasLoadedEdits { schedulePreview(selectedAsset) }
    }

    func toggleOriginal() {
        guard canCompareOriginal, let asset = selectedAsset else { return }
        showsOriginal.toggle()
        schedulePreview(asset)
    }

    private func schedulePreview(_ asset: PhotoAsset) {
        previewTask?.cancel()
        let request = UUID()
        requestID = request
        isRendering = true
        let original = showsOriginal && canCompareOriginal
        var snapshot = original ? PhotoAdjustments() : edits
        if original {
            // 保留构图，使切换前后的画面保持对齐。
            snapshot.crop = edits.crop
            if edits.hdrLimit != .off { snapshot.hdrLimit = .full }
        }
        if tool == .crop {
            snapshot.crop = draftCrop
            snapshot.crop.x = 0
            snapshot.crop.y = 0
            snapshot.crop.width = 1
            snapshot.crop.height = 1
        } else if previewUsesFullFrame {
            snapshot.crop = PhotoCrop()
        }
        let showDepth = showDepth
        let output: ImageRenderer.PreviewOutput
        if showDepth { output = .standard }
        else if previewsSDR { output = .sdrProof }
        else { output = snapshot.hdrLimit == .off ? .standard : .hdr }
        // 修复时看清纹理。此预览开关不会改变保存参数或导出效果。
        if tool == .retouch { snapshot.lens.enabled = false }
        let overlayMask = tool == .masks && showMaskOverlay ? selectedMask : nil
        let repository = repository, renderer = renderer, histogramComputer = histogramComputer
        previewTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(40))
                let source = try await repository.originalURL(for: asset)
                let image = try await renderer.preview(source: source, edits: snapshot, showDepth: showDepth,
                                                       overlayMask: overlayMask, output: output)
                let histogram = try await histogramComputer.compute(image)
                let hasDepth = await renderer.hasDepth(source: source)
                let faceCount = snapshot.hasPortraitAdjustments ? await renderer.detectedPortraitFaceCount(for: source) : nil
                guard !Task.isCancelled, let self, self.requestID == request, self.selectedID == asset.id else { return }
                self.preview = image
                self.histogram = histogram
                self.hasDepth = hasDepth
                self.detectedPortraitFaceCount = faceCount
                let rotated = (5...8).contains(asset.metadata?.imageOrientation ?? 1) != (snapshot.crop.turns % 2 != 0)
                let size = rotated ? CGSize(width: asset.height, height: asset.width) : CGSize(width: asset.width, height: asset.height)
                self.previewPixelSize = CGSize(width: (snapshot.crop.width * size.width).rounded(),
                                               height: (snapshot.crop.height * size.height).rounded())
                self.isRendering = false
            } catch {
                guard !Task.isCancelled, let self, self.requestID == request else { return }
                self.isRendering = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func beginEdit() {
        if gestureOriginal == nil { gestureOriginal = edits }
    }

    func finishEdit() {
        guard let original = gestureOriginal else { return }
        gestureOriginal = nil
        guard original != edits else { return }
        appendUndo(original)
    }

    func change(_ mutation: (inout PhotoAdjustments) -> Void) {
        guard hasLoadedEdits, let asset = selectedAsset else { return }
        let previous = edits
        var next = previous
        mutation(&next)
        guard next != previous else { return }
        if gestureOriginal == nil { appendUndo(previous) }
        showsOriginal = false
        record.edits = next
        if selectedMask == nil { selectedMaskID = next.masks.last?.id }
        saveRecord(for: asset.id)
        schedulePreview(asset)
    }

    private func appendUndo(_ previous: PhotoAdjustments) {
        currentHistory.undo.append(previous)
        if currentHistory.undo.count > 50 { currentHistory.undo.removeFirst() }
        currentHistory.redo.removeAll()
        if let selectedID { histories[selectedID] = currentHistory }
    }

    func undo() {
        finishEdit()
        guard let asset = selectedAsset, let previous = currentHistory.undo.popLast() else { return }
        currentHistory.redo.append(edits)
        restore(previous, asset: asset)
    }

    func redo() {
        finishEdit()
        guard let asset = selectedAsset, let next = currentHistory.redo.popLast() else { return }
        currentHistory.undo.append(edits)
        restore(next, asset: asset)
    }

    private func restore(_ next: PhotoAdjustments, asset: PhotoAsset) {
        showsOriginal = false
        record.edits = next
        draftCrop = next.crop
        if selectedMask == nil { selectedMaskID = next.masks.last?.id }
        histories[asset.id] = currentHistory
        saveRecord(for: asset.id)
        schedulePreview(asset)
    }

    private func saveRecord(for id: UUID) {
        record.revision += 1
        cachedRecords[id] = record
        let snapshot = record
        // 仓库仅接受较新修订，连续拖动和切换标签时保存顺序不会覆盖最新参数。
        Task { [weak self, adjustmentRepository] in
            do { try await adjustmentRepository?.saveAdjustments(snapshot, for: id) }
            catch { self?.errorMessage = error.localizedDescription }
        }
    }

    func applyStylePreset(_ preset: PhotoStylePreset) {
        finishEdit()
        change { preset.apply(to: &$0) }
    }

    func saveStylePreset(name: String, replacing id: UUID?) async -> UUID? {
        guard hasLoadedEdits, !isUpdatingStylePresets, let stylePresetRepository else { return nil }
        let preset = PhotoStylePreset(id: id ?? UUID(), name: name, edits: edits)
        isUpdatingStylePresets = true
        defer { isUpdatingStylePresets = false }
        await start()
        do {
            stylePresets = try await stylePresetRepository.savePhotoStylePresets([preset], replacingExisting: true)
            return preset.id
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func importStylePresets(_ urls: [URL]) async {
        guard !urls.isEmpty, !isUpdatingStylePresets, let stylePresetRepository else { return }
        isUpdatingStylePresets = true
        defer { isUpdatingStylePresets = false }
        await start()
        // 用户选择的文件可能来自云盘，读取时保留授权并避开主线程。
        let result = await Task.detached(priority: .userInitiated) {
            var presets: [PhotoStylePreset] = []
            var failures: [String] = []
            for url in urls {
                do { presets.append(try Self.readStylePreset(at: url)) }
                catch { failures.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
            }
            return (presets, failures)
        }.value
        var failures = result.1
        do {
            if !result.0.isEmpty {
                stylePresets = try await stylePresetRepository.savePhotoStylePresets(result.0, replacingExisting: false)
            }
        } catch { failures.append(error.localizedDescription) }
        if !failures.isEmpty { errorMessage = failures.joined(separator: "\n") }
    }

    private nonisolated static func readStylePreset(at url: URL) throws -> PhotoStylePreset {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        let details = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard details.isRegularFile == true, (details.fileSize ?? 0) <= PhotoStylePreset.maximumFileSize else {
            throw StudioError.invalidPreset
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: PhotoStylePreset.maximumFileSize + 1) ?? Data()
        return try PhotoStylePreset.decodeFile(data)
    }

    func setWhiteBalance(_ mode: WhiteBalance) {
        if mode == .auto {
            Task { await autoAdjust(light: false) }
        } else {
            change {
                $0.whiteBalance = mode
                $0[.temperature] = 0
                $0[.tint] = 0
            }
        }
    }

    func autoAdjust(light: Bool) async {
        guard let asset = selectedAsset, hasLoadedEdits else { return }
        let revision = record.revision
        do {
            let source = try await repository.originalURL(for: asset)
            let suggested = try await renderer.automaticSettings(source: source)
            guard selectedID == asset.id, revision == record.revision else { return }
            change {
                $0.whiteBalance = .auto
                $0[.temperature] = suggested.temperature
                $0[.tint] = suggested.tint
                if light { $0[.exposure] = suggested.exposure }
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func presetThumbnail(_ preset: StudioPreset, for asset: PhotoAsset) async -> CGImage? {
        guard let url = try? await repository.originalURL(for: asset) else { return nil }
        return try? await presetRenderer.presetThumbnail(source: url, preset: preset)
    }

    func editMask(_ id: UUID, _ changeMask: (inout PhotoMask) -> Void) {
        change { edits in
            guard let index = edits.masks.firstIndex(where: { $0.id == id }) else { return }
            changeMask(&edits.masks[index])
        }
    }

    func addMask(_ kind: MaskKind) {
        guard kind != .depth || hasDepth else { return }
        let mask = PhotoMask(kind: kind)
        change { $0.masks.append(mask) }
        selectedMaskID = mask.id
        showMaskOverlay = true
    }

    func activateInput(_ input: CanvasInput) {
        showsOriginal = false
        pendingInput = pendingInput == input ? nil : input
        if let selectedAsset { schedulePreview(selectedAsset) }
    }

    func finishDrawing(_ points: [PhotoPoint], input: CanvasInput) {
        guard let first = points.first, let last = points.last else { return }
        let stroke = PhotoStroke(points: points, size: brushSize, feather: brushFeather, flow: brushFlow)
        switch input {
        case .color:
            change { $0.pointColor.sample = last }
        case .whiteBalance:
            guard let asset = selectedAsset else { break }
            let revision = record.revision
            Task {
                do {
                    let url = try await repository.originalURL(for: asset)
                    let sample = try await renderer.whiteBalance(source: url, point: last)
                    guard self.selectedID == asset.id, self.record.revision == revision else { return }
                    change {
                        $0.whiteBalance = .original
                        $0[.temperature] = sample.temperature
                        $0[.tint] = sample.tint
                    }
                } catch { errorMessage = error.localizedDescription }
            }
        case .focus:
            change { $0.lens.focus = last; $0.lens.enabled = true }
        case .retouchSource:
            retouchSource = last
        case .retouch:
            guard edits.retouches.count < 64 else { return }
            let operation = RetouchStroke(mode: retouchMode, stroke: stroke, source: retouchSource,
                                          detectObject: detectRetouchObject, personOnly: retouchPeopleOnly)
            change { $0.retouches.append(operation) }
        case .mask:
            guard let mask = selectedMask else { return }
            if mask.kind == .brush {
                guard mask.strokes.count < 64 else { return }
                var paint = stroke; paint.subtract = eraseBrush
                editMask(mask.id) { $0.strokes.append(paint) }
            } else if [.object, .color].contains(mask.kind) {
                editMask(mask.id) { $0.start = last }
            } else if [.linear, .radial].contains(mask.kind) {
                editMask(mask.id) { $0.start = first; $0.end = last }
            }
        case .refine:
            guard edits.lens.refinements.count < 64 else { return }
            var paint = stroke; paint.subtract = eraseBrush
            change { $0.lens.refinements.append(paint) }
        case .crop:
            let width = abs(first.x - last.x), height = abs(first.y - last.y)
            guard width >= 0.015, height >= 0.015 else { return }
            draftCrop.x = min(first.x, last.x); draftCrop.y = min(first.y, last.y)
            draftCrop.width = width; draftCrop.height = height
        }
        if [.color, .whiteBalance, .focus, .retouchSource].contains(input) {
            pendingInput = nil
            if let selectedAsset { schedulePreview(selectedAsset) }
        }
    }

    func rotateCrop() {
        let old = draftCrop
        draftCrop.turns = (old.turns + (old.mirrored ? 3 : 1)) % 4
        draftCrop.x = 1 - old.y - old.height; draftCrop.y = old.x
        draftCrop.width = old.height; draftCrop.height = old.width
        if let selectedAsset { schedulePreview(selectedAsset) }
    }

    func flipCrop() {
        draftCrop.mirrored.toggle()
        draftCrop.angle = -draftCrop.angle
        draftCrop.x = 1 - draftCrop.x - draftCrop.width
        if let selectedAsset { schedulePreview(selectedAsset) }
    }

    func straightenCrop(_ angle: Double) {
        draftCrop.angle = angle
        if let selectedAsset { schedulePreview(selectedAsset) }
    }

    func selectCropAspect(_ ratio: Double?) {
        var width = 1.0, height = 1.0
        if let ratio, let size = previewPixelSize, size.height > 0 {
            let current = size.width / size.height
            if current > ratio { width = ratio / current } else { height = current / ratio }
        }
        draftCrop.width = width; draftCrop.height = height
        draftCrop.x = (1 - width) / 2; draftCrop.y = (1 - height) / 2
    }

    func finishCrop(apply: Bool) {
        if apply {
            let crop = draftCrop
            change { $0.crop = crop }
        }
        tool = .edit
    }

    public func thumbnail(for asset: PhotoAsset) async -> CGImage? {
        do {
            let url = try await repository.originalURL(for: asset)
            return try await thumbnails.load(assetID: asset.id, url: url)
        } catch { return nil }
    }
    public func selectAdjacent(_ direction: Int) {
        guard !assets.isEmpty else { return }
        let current = assets.firstIndex { $0.id == selectedID } ?? 0
        let next = min(assets.count - 1, max(0, current + direction))
        select(assets[next])
    }

    public func requestExport() {
        guard canExport, let asset = selectedAsset else { return }
        // 打开选项时固定图片和调整，联机拍摄或切换照片不会改变此次导出来源。
        exportSelection = PhotoExportSelection(asset: asset, edits: edits)
    }

    func exportPreview(for selection: PhotoExportSelection, banner: CaptureBannerOptions?,
                       emptyBannerText: String) async throws -> (CGImage, Bool) {
        let source = try await repository.originalURL(for: selection.asset)
        return try await renderer.exportPreview(source: source, edits: selection.edits, banner: banner, emptyBannerText: emptyBannerText)
    }

    public func exportJPEG(to destination: URL) async {
        guard let asset = selectedAsset, hasLoadedEdits else { return }
        var options = PhotoExportOptions()
        options.metadataPolicy = exportMetadataPolicy
        await exportPhoto(to: destination, selection: PhotoExportSelection(asset: asset, edits: edits), options: options)
    }

    public func exportPhoto(to destination: URL, selection: PhotoExportSelection, options: PhotoExportOptions) async {
        guard !isExporting else { return }
        isExporting = true
        defer { isExporting = false }
        do {
            let source = try await repository.originalURL(for: selection.asset)
            let project = source.deletingLastPathComponent().deletingLastPathComponent().resolvingSymlinksInPath()
            let target = destination.resolvingSymlinksInPath().standardizedFileURL
            // 用户可选择项目外任何目的地；禁止从保存面板覆盖项目内部受管理数据。
            guard !target.path.hasPrefix(project.path + "/") else { throw StudioError.originalOverwrite }
            try await exporter.export(source: source, destination: target, edits: selection.edits, options: options)
        } catch { errorMessage = error.localizedDescription }
    }

    public func exportData(selection: PhotoExportSelection, options: PhotoExportOptions) async -> Data? {
        guard !isExporting else { return nil }
        isExporting = true
        defer { isExporting = false }
        do {
            let source = try await repository.originalURL(for: selection.asset)
            return try await renderer.encode(source: source, edits: selection.edits, options: options)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }
    deinit { observation?.cancel(); previewTask?.cancel(); loadTask?.cancel() }
}
