import Foundation
import ImageCaptureCore
import SharedContracts

/// 会话状态在主线程上维护。无需访问状态的代理回调可在系统队列上执行。
@MainActor
public final class NikonUSBCameraAdapter: NSObject, CameraCardManaging {
    private static let nikonVendorID = 0x04b0
    private static let photoExtensions: Set<String> = ["nef", "nrw", "jpg", "jpeg", "heic", "heif", "tif", "tiff"]

    private struct CatalogEntry {
        let photo: CameraFile
        let file: ICCameraFile
        let date: Date
    }

    private struct Download {
        let id: UUID
        let folder: URL
        let destination: URL
        let continuation: CheckedContinuation<Void, Error>
        var progress: Progress?
    }

    private struct CardDeletion {
        let token: UUID
        let idsByObject: [ObjectIdentifier: String]
        let continuation: CheckedContinuation<Void, Error>
        var progress: Progress?
    }

    private let makeBrowser: () -> ICDeviceBrowser
    private var browser: ICDeviceBrowser?
    private var camera: ICCameraDevice?
    private var cardSessionID: UUID?
    private var state: CameraState = .disconnected
    private var catalogReady = false
    private var catalog: [String: CatalogEntry] = [:]
    private var enqueued: Set<String> = []
    private var download: Download?
    private var deletion: CardDeletion?
    private var subscribers: [UUID: AsyncStream<CameraEvent>.Continuation] = [:]

    public override convenience init() { self.init(makeBrowser: { ICDeviceBrowser() }) }

    init(makeBrowser: @escaping () -> ICDeviceBrowser) {
        self.makeBrowser = makeBrowser
        super.init()
    }

    public func events() async -> AsyncStream<CameraEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: CameraEvent.self)
        subscribers[id] = continuation
        continuation.yield(.stateChanged(state))
        continuation.yield(.deviceNameChanged(camera?.name))
        continuation.yield(.catalogReadyChanged(catalogReady))
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.subscribers[id] = nil }
        }
        return stream
    }

    public func connect() async throws {
        guard browser == nil else { return }
        let discovery = makeBrowser()
        browser = discovery
        setState(.connecting)
        #if os(iOS)
        let authorization = await discovery.requestContentsAuthorization()
        guard browser === discovery else { return }
        guard authorization == .authorized else {
            stop(nextState: .failed)
            throw StudioError.cameraAccessDenied
        }
        #endif
        discovery.delegate = self
        let mask = ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue
        discovery.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: mask) ?? .camera
        discovery.start()
    }

    public func disconnect() async {
        stop(nextState: .disconnected)
    }

    public func importLatestPhoto() async throws {
        try requireCatalog()
        let newest = catalog.values.filter { !enqueued.contains($0.photo.id) }.max { left, right in
            if left.date != right.date { return left.date < right.date }
            return left.file.ptpObjectHandle < right.file.ptpObjectHandle
        }
        guard let newest else { throw StudioError.noCameraPhoto }
        enqueue(newest)
    }

    public func cardPhotos() async throws -> CameraCardCatalog {
        try requireCatalog()
        guard let camera, let cardSessionID else { throw StudioError.notConnected }
        let photos = catalog.values.sorted { left, right in
            if left.date != right.date { return left.date > right.date }
            if left.file.ptpObjectHandle != right.file.ptpObjectHandle {
                return left.file.ptpObjectHandle > right.file.ptpObjectHandle
            }
            return left.photo.id < right.photo.id
        }.map { entry in
            CameraCardPhoto(file: entry.photo, date: entry.date == .distantPast ? nil : entry.date,
                            byteCount: entry.file.fileSize, isProtected: entry.file.isLocked)
        }
        return CameraCardCatalog(sessionID: cardSessionID, photos: photos, allowsDeletion: allowsDeletion(on: camera))
    }

    public func cardThumbnail(id: String, sessionID: UUID) async throws -> Data? {
        try Task.checkCancellation()
        _ = try requireCard(sessionID)
        guard let entry = catalog[id] else { throw StudioError.cameraCardChanged }
        let data: Data? = try await withCheckedThrowingContinuation { continuation in
            entry.file.requestThumbnailData(options: nil) { @Sendable data, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: data) }
            }
        }
        try Task.checkCancellation()
        _ = try requireCard(sessionID)
        return data
    }

    public func importCardPhotos(_ selection: CameraCardSelection) async throws {
        let entries = try selectedEntries(selection).sorted { $0.date < $1.date }
        for entry in entries { enqueue(entry) }
    }

    public func deleteCardPhotos(_ selection: CameraCardSelection) async throws {
        try Task.checkCancellation()
        let camera = try requireCard(selection.sessionID)
        let entries = try selectedEntries(selection)
        guard !entries.isEmpty else { return }
        guard download == nil, deletion == nil else { throw StudioError.cameraPhotoInTransfer }
        guard allowsDeletion(on: camera), entries.allSatisfy({ !$0.file.isLocked }) else {
            throw StudioError.cameraDeleteRestricted
        }
        let idsByObject = Dictionary(uniqueKeysWithValues: entries.map { (ObjectIdentifier($0.file), $0.photo.id) })
        let token = UUID()
        // 仅用本次请求返回的成功项更新目录。部分失败时保留未删项。
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            deletion = CardDeletion(token: token, idsByObject: idsByObject, continuation: continuation)
            let progress = camera.requestDeleteFiles(entries.map(\.file), deleteFailed: { @Sendable _ in },
                completion: { @Sendable [weak self] result, error in
                    let deleted = Set(result[.successful, default: []].map(ObjectIdentifier.init))
                    Task { @MainActor in
                        guard self?.deletion?.token == token else { return }
                        self?.finishDeletion(deleted: deleted, error: error)
                    }
                })
            deletion?.progress = progress
        }
    }

    public func download(_ photo: CameraFile, to destination: URL) async throws {
        try Task.checkCancellation()
        try requireCatalog()
        guard let file = catalog[photo.id]?.file else { throw StudioError.unknownFile }
        guard download == nil else { throw StudioError.cameraDownloadFailed }

        let id = UUID()
        let directory = destination.deletingLastPathComponent()
        let folder = directory.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        // 每次传输使用独立临时目录。只在成功回调后把完整文件移入现有导入队列。
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                download = Download(id: id, folder: folder, destination: destination, continuation: continuation)
                let progress = file.requestDownload(options: [
                    .downloadsDirectoryURL: folder,
                    .saveAsFilename: destination.lastPathComponent,
                    .deleteAfterSuccessfulDownload: false,
                    .sidecarFiles: false
                ]) { @Sendable [weak self] filename, error in
                    Task { @MainActor in
                        guard let self, self.download?.id == id else {
                            try? FileManager.default.removeItem(at: folder)
                            return
                        }
                        self.finishDownload(filename: filename, error: error)
                    }
                }
                download?.progress = progress
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard self?.download?.id == id else { return }
                self?.cancelDownload(CancellationError())
            }
        }
    }

    private func finishDownload(filename: String?, error: (any Error)?) {
        guard let current = download else { return }
        download = nil
        defer { try? FileManager.default.removeItem(at: current.folder) }
        do {
            if let error { throw error }
            let name = filename ?? current.destination.lastPathComponent
            guard !name.isEmpty, name != ".", name != "..", (name as NSString).lastPathComponent == name else {
                throw StudioError.cameraDownloadFailed
            }
            let file = current.folder.appendingPathComponent(name)
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) > 0 else {
                throw StudioError.cameraDownloadFailed
            }
            try FileManager.default.moveItem(at: file, to: current.destination)
            current.continuation.resume()
        } catch {
            current.continuation.resume(throwing: error)
        }
    }

    private func cancelDownload(_ error: any Error) {
        download?.progress?.cancel()
        finishDownload(filename: nil, error: error)
    }

    private func finishDeletion(deleted: Set<ObjectIdentifier>, error: (any Error)?) {
        guard let current = deletion else { return }
        deletion = nil
        let deletedIDs = deleted.compactMap { current.idsByObject[$0] }
        for id in deletedIDs { catalog[id] = nil }
        if !deletedIDs.isEmpty { emit(.cardPhotosChanged) }
        if let error { current.continuation.resume(throwing: error) }
        else if deletedIDs.count != current.idsByObject.count {
            current.continuation.resume(throwing: StudioError.cameraDeleteIncomplete)
        } else { current.continuation.resume() }
    }

    private func cancelDeletion() {
        deletion?.progress?.cancel()
        finishDeletion(deleted: [], error: StudioError.notConnected)
    }

    private func stop(nextState: CameraState) {
        let discovery = browser
        browser = nil
        let connected = camera
        camera = nil
        cardSessionID = nil
        cancelDownload(StudioError.notConnected)
        cancelDeletion()
        catalog.removeAll()
        connected?.delegate = nil
        connected?.requestCloseSession()
        discovery?.delegate = nil
        discovery?.stop()
        emit(.deviceNameChanged(nil))
        setState(nextState)
        setCatalogReady(false)
    }

    private func publishFailure(_ error: any Error) {
        stop(nextState: .failed)
        emit(.connectionFailed(error.localizedDescription))
    }

    private func setState(_ value: CameraState) {
        guard state != value else { return }
        state = value
        emit(.stateChanged(value))
    }

    private func setCatalogReady(_ ready: Bool) {
        guard catalogReady != ready else { return }
        catalogReady = ready
        emit(.catalogReadyChanged(ready))
    }

    private func requireCatalog() throws {
        guard state == .connected else { throw StudioError.notConnected }
        guard catalogReady else { throw StudioError.cameraCatalogReading }
    }

    private func requireCard(_ sessionID: UUID) throws -> ICCameraDevice {
        try requireCatalog()
        guard let camera, cardSessionID == sessionID else { throw StudioError.cameraCardChanged }
        return camera
    }

    private func selectedEntries(_ selection: CameraCardSelection) throws -> [CatalogEntry] {
        _ = try requireCard(selection.sessionID)
        return try selection.photoIDs.map { id in
            guard let entry = catalog[id] else { throw StudioError.cameraCardChanged }
            return entry
        }
    }

    private func allowsDeletion(on camera: ICCameraDevice) -> Bool {
        !camera.isLocked && camera.capabilities.contains(ICDeviceCapability.cameraDeviceCanDeleteOneFile.rawValue)
    }

    private func emit(_ event: CameraEvent) {
        for subscriber in subscribers.values { subscriber.yield(event) }
    }

    private func enqueue(_ entry: CatalogEntry) {
        if enqueued.insert(entry.photo.id).inserted { emit(.fileAdded(entry.photo)) }
    }

    private func entry(for item: ICCameraItem, on device: ICCameraDevice) -> CatalogEntry? {
        guard let file = item as? ICCameraFile, let name = file.originalFilename ?? file.name,
              Self.photoExtensions.contains((name as NSString).pathExtension.lowercased()) else { return nil }
        var identifier = device.uuidString ?? "\(device.usbProductID):\(device.usbLocationID)"
        #if os(macOS)
        if let serial = device.serialNumberString, !serial.isEmpty { identifier = "\(device.usbProductID):\(serial)" }
        #endif
        let date = file.fileCreationDate ?? file.creationDate ?? .distantPast
        let folder = file.parentFolder?.name ?? ""
        let id = "\(identifier)|\(file.ptpObjectHandle)|\(folder)|\(name)|\(file.fileSize)|\(date.timeIntervalSince1970)"
        return CatalogEntry(photo: CameraFile(id: id, name: name), file: file, date: date)
    }

    private func select(_ device: ICDevice) {
        guard camera == nil, let nikon = device as? ICCameraDevice,
              device.usbVendorID == Self.nikonVendorID,
              device.transportType == ICDeviceTransport.transportTypeUSB.rawValue else { return }
        camera = nikon
        cardSessionID = UUID()
        nikon.delegate = self
        emit(.deviceNameChanged(nikon.name))
        setState(.connecting)
        nikon.requestOpenSession()
    }

    private func removed(_ device: ICDevice) {
        guard camera === device else { return }
        camera = nil
        cardSessionID = nil
        device.delegate = nil
        cancelDownload(StudioError.notConnected)
        cancelDeletion()
        catalog.removeAll()
        emit(.deviceNameChanged(nil))
        setState(.connecting)
        setCatalogReady(false)
        // 仍在浏览时支持热插拔，先跳过 SDK 可能尚未从列表移除的设备。
        for candidate in browser?.devices ?? [] where candidate !== device { select(candidate) }
    }
}

extension NikonUSBCameraAdapter: @preconcurrency ICDeviceBrowserDelegate {
    public func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard self.browser === browser else { return }
        select(device)
    }

    public func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        guard self.browser === browser else { return }
        removed(device)
    }
}

extension NikonUSBCameraAdapter: @preconcurrency ICCameraDeviceDelegate {
    public func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {
        guard device === camera else { return }
        if let error {
            publishFailure(error)
        } else {
            // 会话打开后即可显示已连接，存储卡目录由独立的完成回调更新。
            setState(.connected)
        }
    }

    public func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {
        guard device === camera else { return }
        if let error { publishFailure(error) }
        else { stop(nextState: .disconnected) }
    }

    public func didRemove(_ device: ICDevice) { removed(device) }

    public func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        guard device === camera else { return }
        // 初始目录只为手动导入和重试建立索引，避免把卡上旧照片全部加入队列。
        for item in device.mediaFiles ?? [] {
            if let entry = entry(for: item, on: device) { catalog[entry.photo.id] = entry }
        }
        setState(.connected)
        setCatalogReady(true)
    }

    public func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
        guard self.camera === camera else { return }
        var changed = false
        for item in items {
            guard let entry = entry(for: item, on: camera) else { continue }
            catalog[entry.photo.id] = entry
            changed = true
            if catalogReady { enqueue(entry) }
        }
        if catalogReady && changed { emit(.cardPhotosChanged) }
    }

    public func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {
        guard self.camera === camera else { return }
        var changed = false
        for item in items {
            if let entry = entry(for: item, on: camera), catalog.removeValue(forKey: entry.photo.id) != nil {
                changed = true
            }
        }
        if catalogReady && changed { emit(.cardPhotosChanged) }
    }

    public nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}
    public nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}
    public nonisolated func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    public nonisolated func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}

    // ImageCaptureCore 会在设备操作队列发送 PTP 事件。照片通过 didAdd 接收，
    // 因此这里可以直接忽略事件，不进入主线程隔离的会话状态。
    public nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}

    public nonisolated func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    public nonisolated func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}
