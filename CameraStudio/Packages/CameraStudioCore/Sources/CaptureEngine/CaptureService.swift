import Foundation
import SharedContracts

public enum CaptureUpdate: Sendable {
    case camera(CameraState)
    case catalogReady(Bool)
    case cardPhotosChanged
    case deviceName(String?)
    case cameraError(String)
    case transfers([TransferTask])
    case imported(PhotoAsset)
}

/// 单消费者串行下载；失败项保留在队列中，显式重试，后续照片仍继续处理。
public actor CaptureService {
    private let camera: any CameraProvider
    private let repository: any AssetRepository
    private let temporaryDirectory: URL
    private var tasks: [TransferTask] = []
    private var eventTask: Task<Void, Never>?
    private var worker: Task<Void, Never>?
    private var deletingPhotoIDs: Set<String> = []
    private var subscribers: [UUID: AsyncStream<CaptureUpdate>.Continuation] = [:]

    public init(camera: any CameraProvider, repository: any AssetRepository, temporaryDirectory: URL) {
        self.camera = camera; self.repository = repository; self.temporaryDirectory = temporaryDirectory
    }

    public func updates() -> AsyncStream<CaptureUpdate> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<CaptureUpdate>.makeStream()
        subscribers[id] = continuation
        continuation.yield(.transfers(tasks))
        continuation.onTermination = { [weak self] _ in Task { await self?.removeSubscriber(id) } }
        return stream
    }

    public func start() async throws {
        if eventTask == nil {
            // 先订阅再连接，确保不会遗漏连接过程中产生的照片事件。
            let stream = await camera.events()
            eventTask = Task { [weak self] in
                for await event in stream {
                    guard !Task.isCancelled else { break }
                    await self?.receive(event)
                }
            }
        }
        try await camera.connect()
    }

    public func disconnect() async { await camera.disconnect() }

    public func importLatestPhoto() async throws {
        guard let camera = camera as? any CameraPhotoImporting else { throw StudioError.noCameraPhoto }
        try await camera.importLatestPhoto()
    }

    private func cardCamera() throws -> any CameraCardManaging {
        guard let card = camera as? any CameraCardManaging else { throw StudioError.cameraCardUnavailable }
        return card
    }

    public func cardPhotos() async throws -> CameraCardCatalog {
        try await cardCamera().cardPhotos()
    }

    public func cardThumbnail(id: String, sessionID: UUID) async throws -> Data? {
        try await cardCamera().cardThumbnail(id: id, sessionID: sessionID)
    }

    public func importCardPhotos(_ selection: CameraCardSelection) async throws {
        guard deletingPhotoIDs.isDisjoint(with: selection.photoIDs) else { throw StudioError.cameraDeleteIncomplete }
        try await cardCamera().importCardPhotos(selection)
    }

    public func deleteCardPhotos(_ selection: CameraCardSelection) async throws {
        guard deletingPhotoIDs.isEmpty else { throw StudioError.cameraDeleteIncomplete }
        guard !tasks.contains(where: { selection.photoIDs.contains($0.file.id) &&
            ($0.state == .pending || $0.state == .downloading) }) else { throw StudioError.cameraPhotoInTransfer }
        deletingPhotoIDs = selection.photoIDs
        defer { deletingPhotoIDs.removeAll() }
        try await cardCamera().deleteCardPhotos(selection)
    }

    public func retryFailed() {
        for index in tasks.indices where tasks[index].state == .failed && !deletingPhotoIDs.contains(tasks[index].file.id) {
            tasks[index].state = .pending; tasks[index].error = nil
        }
        publish(.transfers(tasks)); schedule()
    }

    public func snapshot() -> [TransferTask] { tasks }

    private func receive(_ event: CameraEvent) {
        switch event {
        case .stateChanged(let state): publish(.camera(state))
        case .catalogReadyChanged(let ready): publish(.catalogReady(ready))
        case .cardPhotosChanged: publish(.cardPhotosChanged)
        case .deviceNameChanged(let name): publish(.deviceName(name))
        case .connectionFailed(let message): publish(.cameraError(message))
        case .fileAdded(let file):
            guard !deletingPhotoIDs.contains(file.id), !tasks.contains(where: { $0.file.id == file.id }) else { return }
            tasks.append(TransferTask(file: file))
            publish(.transfers(tasks)); schedule()
        }
    }

    private func schedule() {
        guard worker == nil else { return }
        worker = Task { [weak self] in await self?.drain() }
    }

    private func drain() async {
        defer { worker = nil }
        while let index = tasks.firstIndex(where: { $0.state == .pending }) {
            tasks[index].state = .downloading
            publish(.transfers(tasks))
            let file = tasks[index].file
            // 只保留原文件扩展名，远端文件名不能影响本地路径。
            let suffix = URL(fileURLWithPath: file.name).pathExtension
            let temporary = temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(suffix)
            do {
                try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
                try await camera.download(file, to: temporary)
                let asset = try await repository.importFile(at: temporary, originalName: file.name)
                tasks[index].state = .completed
                publish(.imported(asset))
            } catch {
                tasks[index].state = .failed
                tasks[index].error = error.localizedDescription
            }
            try? FileManager.default.removeItem(at: temporary)
            publish(.transfers(tasks))
        }
    }

    private func publish(_ update: CaptureUpdate) {
        for subscriber in subscribers.values { subscriber.yield(update) }
    }
    private func removeSubscriber(_ id: UUID) { subscribers[id] = nil }
    deinit { eventTask?.cancel(); worker?.cancel() }
}
