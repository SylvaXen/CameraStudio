import XCTest
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import SharedContracts
import Infrastructure
@testable import SharedFeatures
import SwiftUI
#if os(macOS)
import AppKit
#endif
import CameraEngine
import CaptureEngine

@MainActor
final class WorkbenchTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func fixture(_ root: URL, orientation: Int = 1) throws -> URL {
        let url = root.appendingPathComponent(UUID().uuidString + ".jpg")
        let context = try XCTUnwrap(CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.25, green: 0.3, blue: 0.35, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }
    func testOpeningLocalFileInitializesLibraryAndSelectsItWhenFollowIsOff() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let first = try fixture(root), second = try fixture(root)
        let repository = try FileAssetRepository(root: root.appendingPathComponent("Project"))
        _ = try await repository.importFile(at: first, originalName: nil)
        let service = CaptureService(camera: MockCameraAdapter(), repository: repository, temporaryDirectory: root.appendingPathComponent("Transfer"))
        let model = WorkbenchModel(repository: repository, capture: service)
        model.followsLatest = false
        // 不先调用 start，模拟 Finder 在窗口出现之前打开文件。
        await model.openFiles([second])
        try await wait { !model.isRendering && model.preview != nil }
        XCTAssertEqual(model.assets.count, 2)
        XCTAssertEqual(model.selectedAsset?.originalName, second.lastPathComponent)
        let selected = try XCTUnwrap(model.selectedAsset)
        let copied = try await repository.originalURL(for: selected)
        XCTAssertEqual(try Data(contentsOf: second), try Data(contentsOf: copied))
    }

    func testConcurrentOpenRequestsAreQueuedAndBadFileDoesNotBlockNext() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let first = try fixture(root), second = try fixture(root), missing = root.appendingPathComponent("missing.jpg")
        let repository = try FileAssetRepository(root: root.appendingPathComponent("Project"))
        let service = CaptureService(camera: MockCameraAdapter(), repository: repository, temporaryDirectory: root.appendingPathComponent("Transfer"))
        let model = WorkbenchModel(repository: repository, capture: service)
        let a = Task { await model.openFiles([missing, first]) }
        let b = Task { await model.openFiles([second]) }
        await a.value; await b.value
        XCTAssertFalse(model.isImporting)
        XCTAssertEqual(model.assets.count, 2)
        XCTAssertEqual(Set(model.assets.map(\.originalName)), Set([first.lastPathComponent, second.lastPathComponent]))
        XCTAssertNotNil(model.errorMessage)
        try await wait { !model.isRendering && model.preview != nil }
    }

    func testOriginalComparisonKeepsCropAndSavedAdjustments() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root)
        let repository = try FileAssetRepository(root: root.appendingPathComponent("Project"))
        let service = CaptureService(camera: MockCameraAdapter(), repository: repository, temporaryDirectory: root.appendingPathComponent("Transfer"))
        let model = WorkbenchModel(repository: repository, capture: service)
        await model.openFiles([source])
        try await wait { !model.isRendering && model.preview != nil && model.hasLoadedEdits }
        model.change { $0[.exposure] = 30; $0.crop.width = 0.5 }
        try await wait { !model.isRendering && model.preview?.width == 40 }
        let edited = try XCTUnwrap(model.preview?.dataProvider?.data)
        let record = model.record

        model.toggleOriginal()
        try await wait { !model.isRendering && model.showsOriginal }
        XCTAssertEqual(model.preview?.width, 40)
        XCTAssertNotEqual(model.preview?.dataProvider?.data, edited)
        XCTAssertEqual(model.record, record)

        model.toggleOriginal()
        try await wait { !model.isRendering && !model.showsOriginal }
        XCTAssertEqual(model.preview?.dataProvider?.data, edited)
        XCTAssertEqual(model.record, record)

        model.tool = .crop
        model.straightenCrop(12)
        model.finishCrop(apply: false)
        XCTAssertEqual(model.record, record)

        model.tool = .crop
        model.straightenCrop(-9)
        model.finishCrop(apply: true)
        XCTAssertEqual(model.edits.crop.angle, -9)
        model.undo()
        XCTAssertEqual(model.edits.crop, record.edits.crop)
        try await wait { !model.isRendering }
    }

    func testExportOptionsKeepSelectedPhotoAndEditsWhileFollowingCapture() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let first = try fixture(root), next = try fixture(root, orientation: 6)
        let repository = try FileAssetRepository(root: root.appendingPathComponent("Project"))
        let service = CaptureService(camera: MockCameraAdapter(), repository: repository, temporaryDirectory: root.appendingPathComponent("Transfer"))
        let model = WorkbenchModel(repository: repository, capture: service)
        await model.openFiles([first])
        try await wait { model.hasLoadedEdits && !model.isRendering }
        model.change { $0.crop.width = 0.5 }
        model.requestExport()
        let selection = try XCTUnwrap(model.exportSelection)
        await model.openFiles([next])
        try await wait { model.hasLoadedEdits && !model.isRendering }
        XCTAssertEqual(model.selectedAsset?.originalName, next.lastPathComponent)
        XCTAssertEqual(selection.asset.originalName, first.lastPathComponent)

        var options = PhotoExportOptions()
        options.format = .png
        let data = await model.exportData(selection: selection, options: options)
        let value = try XCTUnwrap(data)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(value as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, 40)
        XCTAssertEqual(image.height, 40)
    }

    func testPreviewThumbnailAndNavigation() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let first = try fixture(root), second = try fixture(root)
        let repository = try FileAssetRepository(root: root.appendingPathComponent("Project"))
        let service = CaptureService(camera: MockCameraAdapter(), repository: repository, temporaryDirectory: root.appendingPathComponent("Transfer"))
        let model = WorkbenchModel(repository: repository, capture: service)
        await model.openFiles([first, second])
        try await wait { model.preview != nil }
        let asset = try XCTUnwrap(model.selectedAsset)
        let thumbnail = await model.thumbnail(for: asset)
        XCTAssertEqual(thumbnail?.width, 80)
        model.selectAdjacent(-1)
        XCTAssertEqual(model.selectedAsset?.originalName, first.lastPathComponent)
        model.selectAdjacent(-1)
        XCTAssertEqual(model.selectedAsset?.originalName, first.lastPathComponent)
        model.selectAdjacent(1)
        XCTAssertEqual(model.selectedAsset?.originalName, second.lastPathComponent)
        try await wait { model.preview != nil }
        XCTAssertEqual(model.openDocumentIDs.count, 2)
        model.closeDocument(asset.id)
        XCTAssertEqual(model.selectedAsset?.originalName, first.lastPathComponent)
        XCTAssertEqual(model.assets.count, 2, "关闭文档只移除标签，图库原图仍可打开")
        model.closeDocument(try XCTUnwrap(model.selectedID))
        XCTAssertNil(model.selectedID)
        XCTAssertTrue(model.openDocumentIDs.isEmpty)
        model.select(asset)
        try await wait { model.selectedID == asset.id && model.preview != nil }
        // 可选的离屏布局快照供开发者人工检查，不把字体或像素差异当成测试条件。
        if let path = ProcessInfo.processInfo.environment["CAMERASTUDIO_LAYOUT_SNAPSHOT"] {
            if let sample = ProcessInfo.processInfo.environment["CAMERASTUDIO_LAYOUT_SOURCE"] {
                // 商店截图使用专用示例图，正常测试继续使用可重复生成的图像夹具。
                await model.openFiles([URL(fileURLWithPath: sample)])
                XCTAssertEqual(model.selectedAsset?.originalName, URL(fileURLWithPath: sample).lastPathComponent)
                for id in model.openDocumentIDs where id != model.selectedID { model.closeDocument(id) }
            } else {
                model.select(try XCTUnwrap(model.assets.first))
                model.select(asset)
            }
            try await wait { model.preview != nil && !model.isRendering }
            let previousTheme = model.theme
            defer { if model.theme != previousTheme { model.theme = previousTheme } }
            if let sampleTheme = ProcessInfo.processInfo.environment["CAMERASTUDIO_LAYOUT_THEME"].flatMap(StudioTheme.init(rawValue:)) {
                model.theme = sampleTheme
            }
            let exportLayout = ProcessInfo.processInfo.environment["CAMERASTUDIO_LAYOUT_PANEL"] == "export"
            let size = exportLayout ? CGSize(width: 705, height: 440) : CGSize(width: 1440, height: 900)
            let content: AnyView
            if exportLayout {
                model.exportOptions.banner = CaptureBannerOptions()
                model.requestExport()
                let selection = try XCTUnwrap(model.exportSelection)
                content = AnyView(PhotoExportSheet(model: model, selection: selection) { _ in })
            } else {
                content = AnyView(WorkbenchView(model: model, importAction: {}, exportAction: { _, _ in }))
            }
            let view = content.frame(width: size.width, height: size.height)
            #if os(macOS)
            let hosting = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            let light = ProcessInfo.processInfo.environment["CAMERASTUDIO_LAYOUT_APPEARANCE"] == "light"
            window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
            window.contentView = hosting
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()
            // 原生控件需要宿主视图渲染，离屏 ImageRenderer 不支持 AppKit 控件。
            try await Task.sleep(for: .milliseconds(300))
            let representation = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: representation)
            let bitmap = try XCTUnwrap(representation.cgImage)
            #else
            let renderer = SwiftUI.ImageRenderer(content: view)
            let bitmap = try XCTUnwrap(renderer.cgImage)
            #endif
            let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, bitmap, nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
        }
    }

    func testCustomPresetRoundTripsAcrossPhotosAndPreservesLocalEdits() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try [fixture(root), fixture(root)]
        let project = root.appendingPathComponent("Project")
        let repository = try FileAssetRepository(root: project)
        let service = CaptureService(camera: MockCameraAdapter(), repository: repository,
                                     temporaryDirectory: root.appendingPathComponent("Transfer"))
        let model = WorkbenchModel(repository: repository, capture: service)
        await model.openFiles(files)
        try await wait { model.hasLoadedEdits }
        model.change {
            $0.preset = .cool
            $0.presetAmount = 35
            $0[.exposure] = 24
            $0[.contrast] = 17
            $0.crop.width = 0.6
        }
        let saved = await model.saveStylePreset(name: "  Cool Evening  ", replacing: nil)
        let id = try XCTUnwrap(saved)
        let preset = try XCTUnwrap(model.stylePresets.first)
        XCTAssertEqual(preset.id, id)
        XCTAssertEqual(preset.name, "Cool Evening")
        XCTAssertEqual(try PhotoStylePreset.decodeFile(preset.encodedFile()), preset)
        let reopened = try FileAssetRepository(root: project)
        let stored = try await reopened.photoStylePresets()
        XCTAssertEqual(stored, [preset])

        model.select(try XCTUnwrap(model.assets.first))
        try await wait { model.hasLoadedEdits }
        let mask = PhotoMask(kind: .brush)
        model.change {
            $0.crop.width = 0.8
            $0.masks = [mask]
            $0[portrait: .smoothing] = 30
        }
        model.applyStylePreset(preset)
        XCTAssertEqual(model.edits[.exposure], 24)
        XCTAssertEqual(model.edits[.contrast], 17)
        XCTAssertEqual(model.edits.presetAmount, 35)
        XCTAssertEqual(model.edits.crop.width, 0.8)
        XCTAssertEqual(model.edits.masks, [mask])
        XCTAssertEqual(model.edits[portrait: .smoothing], 30)
        model.undo()
        XCTAssertEqual(model.edits[.exposure], 0)
        XCTAssertEqual(model.edits.masks, [mask])
    }

    func testPresetImportSkipsDuplicatesAndReportsInvalidFiles() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try FileAssetRepository(root: root.appendingPathComponent("Project"))
        let service = CaptureService(camera: MockCameraAdapter(), repository: repository,
                                     temporaryDirectory: root.appendingPathComponent("Transfer"))
        let model = WorkbenchModel(repository: repository, capture: service)
        let id = UUID()
        let baseline = PhotoStylePreset(id: id, name: "Neutral", edits: .init())
        var edited = PhotoAdjustments()
        edited[.temperature] = 25
        let changed = PhotoStylePreset(id: id, name: "Neutral", edits: edited)
        let first = root.appendingPathComponent("first.json")
        let second = root.appendingPathComponent("second.json")
        let broken = root.appendingPathComponent("broken.json")
        try baseline.encodedFile().write(to: first)
        try changed.encodedFile().write(to: second)
        try Data("{}".utf8).write(to: broken)

        // 在无照片的工作台导入，重名冲突保留两种风格，坏文件不阻塞有效文件。
        await model.importStylePresets([first, broken, second, first, second])
        XCTAssertNil(model.selectedAsset)
        XCTAssertEqual(model.stylePresets.count, 2)
        XCTAssertEqual(Set(model.stylePresets.map(\.id)).count, 2)
        XCTAssertEqual(model.stylePresets.first, baseline)
        XCTAssertEqual(model.stylePresets.last?.withID(id), changed)
        XCTAssertTrue(model.errorMessage?.contains("broken.json") == true)
    }

    func testClosingAllPhotosClearsCanvasAndPreservesEdits() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let files = try [fixture(root), fixture(root)]
        let repository = try FileAssetRepository(root: root.appendingPathComponent("Project"))
        let service = CaptureService(camera: MockCameraAdapter(), repository: repository,
                                     temporaryDirectory: root.appendingPathComponent("Transfer"))
        let model = WorkbenchModel(repository: repository, capture: service)
        await model.openFiles(files)
        try await wait { model.hasLoadedEdits && model.preview != nil }
        XCTAssertEqual(model.openDocumentIDs.count, 2)
        let photo = try XCTUnwrap(model.selectedAsset)

        model.change { $0[.exposure] = 1 }
        model.tool = .crop
        model.closeAllDocuments()
        XCTAssertTrue(model.openDocumentIDs.isEmpty)
        XCTAssertNil(model.selectedAsset)
        XCTAssertNil(model.preview)
        XCTAssertFalse(model.isRendering)
        XCTAssertFalse(model.canUndo)
        XCTAssertEqual(model.tool, .edit)
        XCTAssertEqual(model.assets.count, 2)

        // 重新打开同一照片时，关闭前已经应用的调整和撤销记录仍可用。
        model.select(photo)
        try await wait { model.hasLoadedEdits && model.preview != nil }
        XCTAssertEqual(model.edits[.exposure], 1)
        XCTAssertTrue(model.canUndo)
    }

    func testLegacyRecipeIsIgnoredAndPreservedDuringPreviewAndExport() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root, orientation: 6)
        let project = root.appendingPathComponent("Project")
        let repository = try FileAssetRepository(root: project)
        let asset = try await repository.importFile(at: source, originalName: nil)
        let recipes = project.appendingPathComponent("Recipes")
        try FileManager.default.createDirectory(at: recipes, withIntermediateDirectories: true)
        let recipeURL = recipes.appendingPathComponent(asset.id.uuidString + ".json")
        // 模拟一个来自旧版或未知版本的配方。它不能影响浏览、导出或图库重开。
        let recipe = Data("{\"schemaVersion\":999,\"nodes\":[{\"typeID\":\"geometry.cropRotate\"}]}".utf8)
        try recipe.write(to: recipeURL)

        let capture = CaptureService(camera: MockCameraAdapter(), repository: repository,
                                     temporaryDirectory: root.appendingPathComponent("Transfer"))
        let model = WorkbenchModel(repository: repository, capture: capture)
        await model.start()
        try await wait { !model.isRendering && model.preview != nil }
        XCTAssertEqual(model.preview?.width, 40)
        XCTAssertEqual(model.preview?.height, 80)

        let exported = root.appendingPathComponent("export.jpg")
        await model.exportJPEG(to: exported)
        let encoded = try XCTUnwrap(CGImageSourceCreateWithURL(exported as CFURL, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(encoded, 0, nil) as? [String: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth as String] as? Int, 40)
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight as String] as? Int, 80)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(try Data(contentsOf: recipeURL), recipe)
        let original = try await repository.originalURL(for: asset)
        XCTAssertEqual(try Data(contentsOf: original), try Data(contentsOf: source))
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("异步编辑或渲染未在时限内完成")
    }
}
