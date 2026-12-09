import XCTest
import Foundation
import CoreGraphics
import ImageIO
import ImageCaptureCore
import UniformTypeIdentifiers
import SharedContracts
@testable import CameraEngine
import CaptureEngine
import Infrastructure

@MainActor
final class FoundationTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 生成真实 JPEG 样本，验证图像元数据与原始文件完整性，而非伪造文件扩展名。
    private func fixture(in root: URL) throws -> URL {
        let url = root.appendingPathComponent("sample.jpg")
        let context = try XCTUnwrap(CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    func testImportPreservesOriginalAndRestoresAfterRestart() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(in: root)
        let project = root.appendingPathComponent("Project")
        let repository = try FileAssetRepository(root: project)
        let asset = try await repository.importFile(at: source, originalName: nil)
        let original = try await repository.originalURL(for: asset)
        XCTAssertEqual(try Data(contentsOf: source), try Data(contentsOf: original))
        XCTAssertEqual(asset.width, 16)
        XCTAssertEqual(asset.height, 12)
        XCTAssertFalse(asset.originalPath.hasPrefix("/"))
        let restored = try FileAssetRepository(root: project)
        let assets = await restored.assets()
        XCTAssertEqual(assets, [asset])
        // 同名输入生成独立资产，禁止后一次导入覆盖先前原图。
        let second = try await restored.importFile(at: source, originalName: nil)
        XCTAssertNotEqual(second.originalPath, asset.originalPath)
    }

    func testInvalidImageDoesNotCommit() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("invalid.jpg")
        try Data("not an image".utf8).write(to: source)
        let project = root.appendingPathComponent("Project")
        let repository = try FileAssetRepository(root: project)
        do {
            _ = try await repository.importFile(at: source, originalName: nil)
            XCTFail("损坏文件不应成为正式资产")
        } catch { XCTAssertTrue(error is StudioError) }
        let assets = await repository.assets()
        XCTAssertTrue(assets.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: project.appendingPathComponent("Originals").path).isEmpty)
    }

    func testOrphanOriginalIsQuarantined() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try FileAssetRepository(root: root)
        let orphan = root.appendingPathComponent("Originals/orphan.jpg")
        try Data([1, 2, 3]).write(to: orphan)
        _ = try FileAssetRepository(root: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Recovery").path).count, 1)
    }

    func testBurstCaptureIsLosslessAndSurvivesReconnect() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(in: root)
        let camera = MockCameraAdapter()
        let repository = try FileAssetRepository(root: root.appendingPathComponent("Project"))
        let service = CaptureService(camera: camera, repository: repository, temporaryDirectory: root.appendingPathComponent("Transfer"))
        try await service.start()
        for _ in 0..<20 { try await camera.simulateCapture(from: source) }
        try await waitFor(service: service, count: 20)
        await service.disconnect()
        try await service.start()
        try await camera.simulateCapture(from: source)
        try await waitFor(service: service, count: 21)
        let assets = await repository.assets()
        XCTAssertEqual(assets.count, 21)
        await service.disconnect()
    }

    func testPTPDelegateAcceptsBackgroundDeviceEvents() async {
        let adapter = NikonUSBCameraAdapter()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                XCTAssertFalse(Thread.isMainThread)
                // 通过 Objective-C 代理调用，复现设备后台回调的入口。
                let delegate: any ICCameraDeviceDelegate = adapter
                delegate.cameraDevice(ICCameraDevice(), didReceivePTPEvent: Data())
                continuation.resume()
            }
        }
    }

    #if os(macOS)
    func testNikonSessionConnectsBeforeCardCatalogIsReady() async throws {
        let browser = NikonTestBrowser()
        let adapter = NikonUSBCameraAdapter(makeBrowser: { browser })
        try await adapter.connect()

        let stream = await adapter.events()
        var events = stream.makeAsyncIterator()
        guard case .stateChanged(.connected)? = await events.next() else {
            return XCTFail("相机会话打开时应立即显示已连接")
        }
        guard case .deviceNameChanged("Z fc")? = await events.next(),
              case .catalogReadyChanged(false)? = await events.next() else {
            return XCTFail("连接成功后应单独等待目录就绪")
        }
        do {
            try await adapter.importLatestPhoto()
            XCTFail("读取目录时尚不能导入最新照片")
        } catch StudioError.cameraCatalogReading {}

        browser.completeCatalog()
        guard case .catalogReadyChanged(true)? = await events.next() else {
            return XCTFail("目录完成时应单独开启导入")
        }
        try await adapter.importLatestPhoto()
        guard case .fileAdded(let photo)? = await events.next() else {
            return XCTFail("手动导入应将目录中的照片加入队列")
        }
        XCTAssertEqual(photo.name, "DSC_0001.NEF")
        await adapter.disconnect()
    }

    func testNikonCardSelectionExpiresOnReconnect() async throws {
        let browser = NikonTestBrowser()
        let adapter = NikonUSBCameraAdapter(makeBrowser: { browser })
        try await adapter.connect()
        browser.completeCatalog()
        let first = try await adapter.cardPhotos()
        let photo = try XCTUnwrap(first.photos.first)
        let selection = CameraCardSelection(sessionID: first.sessionID, photoIDs: [photo.id])

        await adapter.disconnect()
        try await adapter.connect()
        browser.completeCatalog()
        let second = try await adapter.cardPhotos()
        XCTAssertEqual(second.photos, first.photos)
        XCTAssertNotEqual(second.sessionID, first.sessionID)
        do {
            try await adapter.importCardPhotos(selection)
            XCTFail("旧会话的选择不能导入")
        } catch StudioError.cameraCardChanged {}
        do {
            try await adapter.deleteCardPhotos(selection)
            XCTFail("旧会话的选择不能删除")
        } catch StudioError.cameraCardChanged {}
        XCTAssertTrue(browser.camera.deleteRequests.isEmpty)
        await adapter.disconnect()
    }

    func testNikonCardDeletionKeepsProtectedAndFailedPhotos() async throws {
        let browser = NikonTestBrowser()
        browser.camera.photos += [NikonTestPhoto("DSC_0002.JPG"), NikonTestPhoto("DSC_0003.NEF", locked: true)]
        let adapter = NikonUSBCameraAdapter(makeBrowser: { browser })
        try await adapter.connect()
        browser.completeCatalog()
        let before = try await adapter.cardPhotos()
        XCTAssertTrue(before.allowsDeletion)
        XCTAssertEqual(before.photos.count, 3)
        let protected = try XCTUnwrap(before.photos.first { $0.isProtected })
        do {
            try await adapter.deleteCardPhotos(CameraCardSelection(sessionID: before.sessionID, photoIDs: [protected.id]))
            XCTFail("机身锁定的照片不能发出删除请求")
        } catch StudioError.cameraDeleteRestricted {}
        XCTAssertTrue(browser.camera.deleteRequests.isEmpty)

        let unprotectedIDs = Set(before.photos.filter { !$0.isProtected }.map(\.id))
        browser.camera.successfulDeletion = browser.camera.photos.first
        do {
            try await adapter.deleteCardPhotos(CameraCardSelection(sessionID: before.sessionID, photoIDs: unprotectedIDs))
            XCTFail("相机只删除一张时应报告部分失败")
        } catch StudioError.cameraDeleteIncomplete {}
        XCTAssertEqual(browser.camera.deleteRequests, [Set(["DSC_0001.NEF", "DSC_0002.JPG"])])
        let after = try await adapter.cardPhotos()
        XCTAssertEqual(Set(after.photos.map(\.file.name)), Set(["DSC_0002.JPG", "DSC_0003.NEF"]))
        await adapter.disconnect()
    }
    #endif

    func testLatestCameraPhotoUsesTheCaptureQueue() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = try fixture(in: root)
        let camera = CatalogCamera(photo: photo)
        let repository = try FileAssetRepository(root: root.appendingPathComponent("Project"))
        let service = CaptureService(camera: camera, repository: repository,
                                     temporaryDirectory: root.appendingPathComponent("Transfer"))
        try await service.start()
        try await service.importLatestPhoto()
        try await waitFor(service: service, count: 1)
        let tasks = await service.snapshot()
        XCTAssertEqual(tasks.map(\.state), [.completed])
        let assets = await repository.assets()
        let stored = try await repository.originalURL(for: try XCTUnwrap(assets.first))
        XCTAssertEqual(try Data(contentsOf: stored), try Data(contentsOf: photo))
        await service.disconnect()
    }

    func testFailedTransferCanRetryWithoutBlockingFollowingFiles() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(in: root)
        let missing = root.appendingPathComponent("later.jpg")
        let camera = MockCameraAdapter()
        let repository = try FileAssetRepository(root: root.appendingPathComponent("Project"))
        let service = CaptureService(camera: camera, repository: repository, temporaryDirectory: root.appendingPathComponent("Transfer"))
        try await service.start()
        try await camera.simulateCapture(from: missing)
        try await camera.simulateCapture(from: source)
        try await waitFor(service: service, count: 2)
        let initial = await service.snapshot()
        XCTAssertEqual(initial.map(\.state), [.failed, .completed])
        try FileManager.default.copyItem(at: source, to: missing)
        await service.retryFailed()
        try await waitFor(service: service, count: 2)
        let retried = await service.snapshot()
        XCTAssertTrue(retried.allSatisfy { $0.state == .completed })
        let assets = await repository.assets()
        XCTAssertEqual(assets.count, 2)
        await service.disconnect()
    }

    private func waitFor(service: CaptureService, count: Int) async throws {
        // 有界等待真实异步结果，超时明确失败，避免测试挂起。
        for _ in 0..<500 {
            let tasks = await service.snapshot()
            if tasks.count == count && tasks.allSatisfy({ $0.state == .completed || $0.state == .failed }) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("传输队列未在时限内完成")
    }
}

#if os(macOS)
private final class NikonTestBrowser: ICDeviceBrowser {
    let camera = NikonTestDevice()

    override func start() {
        delegate?.deviceBrowser(self, didAdd: camera, moreComing: false)
    }

    override func stop() {}

    func completeCatalog() {
        let delegate = camera.delegate as? any ICCameraDeviceDelegate
        delegate?.cameraDevice(camera, didAdd: camera.mediaFiles ?? [])
        delegate?.deviceDidBecomeReady(withCompleteContentCatalog: camera)
    }
}

private final class NikonTestDevice: ICCameraDevice {
    var photos = [NikonTestPhoto()]
    var successfulDeletion: NikonTestPhoto?
    private(set) var deleteRequests: [Set<String>] = []
    override var usbVendorID: Int32 { 0x04b0 }
    override var transportType: String? { ICDeviceTransport.transportTypeUSB.rawValue }
    override var name: String? { "Z fc" }
    override var capabilities: [String] { [ICDeviceCapability.cameraDeviceCanDeleteOneFile.rawValue] }
    override var mediaFiles: [ICCameraItem]? { photos }

    override func requestOpenSession() { delegate?.device(self, didOpenSessionWithError: nil) }
    override func requestCloseSession() {}

    override func requestDeleteFiles(_ files: [ICCameraItem], deleteFailed: @escaping ([ICDeleteError: ICCameraItem]) -> Void,
                                     completion: @escaping ([ICDeleteResult: [ICCameraItem]], (any Error)?) -> Void) -> Progress? {
        deleteRequests.append(Set(files.compactMap { ($0 as? ICCameraFile)?.originalFilename }))
        let deleted = files.filter { $0 === successfulDeletion }
        completion([.successful: deleted], nil)
        return nil
    }
}

private final class NikonTestPhoto: ICCameraFile {
    let filename: String
    let photoLocked: Bool

    init(_ filename: String = "DSC_0001.NEF", locked: Bool = false) {
        self.filename = filename
        self.photoLocked = locked
        super.init()
    }

    override var originalFilename: String? { filename }
    override var isLocked: Bool { photoLocked }
}
#endif

private struct CatalogCamera: CameraPhotoImporting {
    private let mock = MockCameraAdapter()
    let photo: URL

    func events() async -> AsyncStream<CameraEvent> { await mock.events() }
    func connect() async { await mock.connect() }
    func disconnect() async { await mock.disconnect() }
    func download(_ file: CameraFile, to destination: URL) async throws {
        try await mock.download(file, to: destination)
    }
    func importLatestPhoto() async throws { try await mock.simulateCapture(from: photo) }
}
