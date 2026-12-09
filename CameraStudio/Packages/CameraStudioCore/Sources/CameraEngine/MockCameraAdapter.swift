import Foundation
import SharedContracts

/// 用本地图像模拟拍摄事件，允许在没有 USB 相机时验证接收队列和重连。
public actor MockCameraAdapter: CameraProvider {
    private var connected = false
    private var files: [String: URL] = [:]
    private var subscribers: [UUID: AsyncStream<CameraEvent>.Continuation] = [:]
    public init() {}

    public func events() -> AsyncStream<CameraEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<CameraEvent>.makeStream()
        subscribers[id] = continuation
        continuation.yield(.stateChanged(connected ? .connected : .disconnected))
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(id) }
        }
        return stream
    }

    public func connect() {
        guard !connected else { return }
        emit(.stateChanged(.connecting))
        connected = true
        emit(.stateChanged(.connected))
    }

    public func disconnect() {
        guard connected else { return }
        emit(.stateChanged(.disconnecting))
        connected = false
        emit(.stateChanged(.disconnected))
    }

    public func simulateCapture(from source: URL) throws {
        guard connected else { throw StudioError.notConnected }
        let file = CameraFile(id: UUID().uuidString, name: source.lastPathComponent)
        files[file.id] = source
        emit(.fileAdded(file))
    }

    public func download(_ file: CameraFile, to destination: URL) throws {
        guard connected else { throw StudioError.notConnected }
        guard let source = files[file.id] else { throw StudioError.unknownFile }
        try FileManager.default.copyItem(at: source, to: destination)
    }

    private func emit(_ event: CameraEvent) {
        // 不使用 bufferingNewest：拍摄事件不能因消费者速度慢而被主动丢弃。
        for continuation in subscribers.values { continuation.yield(event) }
    }
    private func removeSubscriber(_ id: UUID) { subscribers[id] = nil }
}
