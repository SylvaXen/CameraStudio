import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Infrastructure
import MetadataEngine
@testable import RenderEngine
import SharedContracts
import UniformTypeIdentifiers
import XCTest

@MainActor
final class PhotoProcessingTests: XCTestCase {
    private func fixture(_ folder: URL, withCaptureInfo: Bool = false) throws -> URL {
        let context = try XCTUnwrap(CGContext(data: nil, width: 160, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for x in 0..<160 {
            let luminance = Double(x) / 220
            let (r, g, b) = x < 80 ? (0.54 + luminance / 3, 0.28, 0.23) : (0.22, 0.37, 0.4 + luminance / 3)
            context.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
            context.fill(CGRect(x: x, y: 0, width: 1, height: 100))
        }
        let type = withCaptureInfo ? UTType.jpeg : .png
        let url = folder.appendingPathComponent(withCaptureInfo ? "test.jpg" : "test.png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        let properties: [String: Any]? = withCaptureInfo ? [
            kCGImagePropertyTIFFDictionary as String: ["Make": "Canon", "Model": "Canon EOS R5"],
            kCGImagePropertyExifDictionary as String: ["LensModel": "RF 50mm", "FNumber": 2.8,
                "FocalLength": 50, "ExposureTime": 1.0 / 250, "ISOSpeedRatings": [100],
                "DateTimeOriginal": "2026:12:08 12:00:00"],
            kCGImagePropertyGPSDictionary as String: ["Latitude": 31.23, "LatitudeRef": "N"]
        ] : nil
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), properties as CFDictionary?)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func rgb(_ image: CGImage, at position: CGPoint) -> [Int] {
        var bytes = [UInt8](repeating: 0, count: 4)
        let pixel = CGRect(x: position.x, y: position.y, width: 1, height: 1)
        bytes.withUnsafeMutableBytes {
            CIContext().render(CIImage(cgImage: image), toBitmap: $0.baseAddress!, rowBytes: 4, bounds: pixel,
                format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        return bytes.prefix(3).map(Int.init)
    }

    func testPackagedMetalLibraryLoadsEveryPhotoKernel() throws {
        for function in PhotoKernel.allCases {
            XCTAssertEqual(try function.load().name, function.rawValue)
        }
    }

    func testCurvePresetAndCropReachBothPreviewAndExport() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root), renderer = RenderEngine.ImageRenderer()
        let original = try await renderer.preview(source: source)
        var edits = PhotoAdjustments()
        edits.preset = .vintage
        edits.curves["red"] = [PhotoPoint(0, 0), PhotoPoint(0.37, 0.75), PhotoPoint(1, 1)]
        let changed = try await renderer.preview(source: source, edits: edits)
        XCTAssertGreaterThan(rgb(changed, at: CGPoint(x: 38, y: 48))[0], rgb(original, at: CGPoint(x: 38, y: 48))[0] + 12)
        edits.crop.x = 0.5
        edits.crop.width = 0.5
        let preview = try await renderer.preview(source: source, edits: edits)
        let data = try await renderer.jpeg(source: source, edits: edits)
        let jpeg = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let output = try XCTUnwrap(CGImageSourceCreateImageAtIndex(jpeg, 0, nil))
        XCTAssertEqual(preview.width, 80)
        XCTAssertEqual(output.width, preview.width)
        XCTAssertEqual(output.height, preview.height)
        let position = CGPoint(x: 40, y: 40)
        for (before, after) in zip(rgb(preview, at: position), rgb(output, at: position)) {
            XCTAssertEqual(before, after, accuracy: 6)
        }
    }

    func testSDRHDRCurveWorksAcrossReferenceWhiteAndWithChannelCurves() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root), renderer = RenderEngine.ImageRenderer()
        let first = CGPoint(x: 35, y: 48), second = CGPoint(x: 75, y: 48)
        var edits = PhotoAdjustments()
        edits[.exposure] = 50
        let clipped = try await renderer.preview(source: source, edits: edits)
        XCTAssertEqual(rgb(clipped, at: first)[0], 255)
        XCTAssertEqual(rgb(clipped, at: second)[0], 255)

        XCTAssertEqual(ToneCurve.sdrHDRPosition(forLinearValue: 1), ToneCurve.referenceWhitePosition)
        edits.curves[ToneCurve.sdrHDRKey] = [.init(0, 0), .init(1, 0.51)]
        let restored = try JSONDecoder().decode(PhotoAdjustments.self, from: JSONEncoder().encode(edits))
        XCTAssertEqual(restored, edits)
        let combined = try await renderer.preview(source: source, edits: restored)
        let firstPixel = rgb(combined, at: first), secondPixel = rgb(combined, at: second)
        XCTAssertGreaterThan(secondPixel[0], firstPixel[0] + 8)
        XCTAssertLessThan(secondPixel[0], 250)
        XCTAssertLessThan(firstPixel[1], rgb(clipped, at: first)[1] - 20)

        let data = try await renderer.jpeg(source: source, edits: restored)
        let jpeg = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let output = try XCTUnwrap(CGImageSourceCreateImageAtIndex(jpeg, 0, nil))
        XCTAssertEqual(rgb(output, at: first)[0], firstPixel[0], accuracy: 6)

        edits.curves[edits.curveKey(for: .red)] = [.init(0, 0.25), .init(1, 0.25)]
        let withRed = try await renderer.preview(source: source, edits: edits)
        XCTAssertLessThan(rgb(withRed, at: first)[0], firstPixel[0] - 20)
        XCTAssertEqual(rgb(withRed, at: first)[1], firstPixel[1], accuracy: 2)
        edits.curves[ToneCurve.sdrHDRKey] = nil
        let redOnly = try await renderer.preview(source: source, edits: edits)
        XCTAssertEqual(rgb(redOnly, at: first)[0], rgb(withRed, at: first)[0], accuracy: 2)
        XCTAssertEqual(rgb(redOnly, at: first)[1], rgb(clipped, at: first)[1], accuracy: 2)
    }

    func testLegacyHDRChannelKeepsItsRange() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root), renderer = RenderEngine.ImageRenderer()
        let position = CGPoint(x: 35, y: 48)
        var edits = PhotoAdjustments()
        edits[.exposure] = 50
        let original = try await renderer.preview(source: source, edits: edits)
        edits.curves["hdr.red"] = [.init(0, 0), .init(1, 0.26)]
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(edits)) as? [String: Any])
        legacy["savedCurveMode"] = "HDR"
        let decoded = try JSONDecoder().decode(PhotoAdjustments.self, from: JSONSerialization.data(withJSONObject: legacy))

        XCTAssertEqual(decoded.curveKey(for: .red), "hdr.red")
        let adjusted = try await renderer.preview(source: source, edits: decoded)
        XCTAssertLessThan(rgb(adjusted, at: position)[0], rgb(original, at: position)[0] - 20)
        XCTAssertEqual(rgb(adjusted, at: position)[1], rgb(original, at: position)[1], accuracy: 2)
    }

    func testHDRLimitConstrainsFloatHighlightsBeforeSDRProofing() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root), renderer = RenderEngine.ImageRenderer()
        let position = CGPoint(x: 44, y: 48)
        let region = CGRect(origin: position, size: CGSize(width: 1, height: 1))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        let context = CIContext()
        func red(_ image: CGImage) -> Float {
            var components = [Float](repeating: 0, count: 4)
            components.withUnsafeMutableBytes {
                context.render(CIImage(cgImage: image), toBitmap: $0.baseAddress!, rowBytes: 16,
                               bounds: region, format: .RGBAf, colorSpace: space)
            }
            return components[0]
        }

        var edits = PhotoAdjustments()
        edits[.exposure] = 75
        edits[.contrast] = 15
        edits.hdrLimit = .full
        let full = try await renderer.preview(source: source, edits: edits, output: .hdr)
        XCTAssertTrue(full.bitmapInfo.contains(.floatComponents))
        XCTAssertGreaterThan(red(full), 2.3)
        let fullProof = try await renderer.preview(source: source, edits: edits, output: .sdrProof)

        edits.hdrLimit = .oneStop
        let constrained = try await renderer.preview(source: source, edits: edits, output: .hdr)
        XCTAssertEqual(red(constrained), 2, accuracy: 0.05)
        let limitedProof = try await renderer.preview(source: source, edits: edits, output: .sdrProof)
        XCTAssertEqual(limitedProof.bitsPerComponent, 8)
        XCTAssertLessThan(rgb(limitedProof, at: position)[0], rgb(fullProof, at: position)[0] - 3)
    }

    func testSDRSettingsApplyToProofAndJPEGWithoutChangingHDR() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root), renderer = RenderEngine.ImageRenderer()
        let position = CGPoint(x: 44, y: 48)
        var edits = PhotoAdjustments()
        edits.hdrLimit = .full
        let hdr = try await renderer.preview(source: source, edits: edits, output: .hdr)
        let proof = try await renderer.preview(source: source, edits: edits, output: .sdrProof)
        edits[sdr: .brightness] = 39
        edits[sdr: .highlightSaturation] = -18
        let restored = try JSONDecoder().decode(PhotoAdjustments.self, from: JSONEncoder().encode(edits))
        XCTAssertEqual(restored, edits)
        let adjustedHDR = try await renderer.preview(source: source, edits: restored, output: .hdr)
        let adjustedProof = try await renderer.preview(source: source, edits: restored, output: .sdrProof)
        XCTAssertEqual(rgb(adjustedHDR, at: position), rgb(hdr, at: position))
        XCTAssertGreaterThan(rgb(adjustedProof, at: position)[0], rgb(proof, at: position)[0] + 10)

        let data = try await renderer.jpeg(source: source, edits: restored)
        let jpeg = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let output = try XCTUnwrap(CGImageSourceCreateImageAtIndex(jpeg, 0, nil))
        for (preview, exported) in zip(rgb(adjustedProof, at: position), rgb(output, at: position)) {
            XCTAssertEqual(preview, exported, accuracy: 5)
        }
    }

    func testStraightenChangesCompositionWithoutBlankEdges() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root), renderer = RenderEngine.ImageRenderer()
        let original = try await renderer.preview(source: source)
        var edits = PhotoAdjustments()
        edits.crop.angle = 14
        let preview = try await renderer.preview(source: source, edits: edits)
        XCTAssertEqual(preview.width, original.width)
        XCTAssertEqual(preview.height, original.height)
        let nearEdge = CGPoint(x: 82, y: 91)
        XCTAssertNotEqual(rgb(preview, at: nearEdge), rgb(original, at: nearEdge))
        for corner in [CGPoint(x: 0, y: 0), CGPoint(x: 159, y: 0), CGPoint(x: 0, y: 99), CGPoint(x: 159, y: 99)] {
            XCTAssertGreaterThan(rgb(preview, at: corner).max() ?? 0, 60)
        }
        let data = try await renderer.jpeg(source: source, edits: edits)
        let jpeg = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let output = try XCTUnwrap(CGImageSourceCreateImageAtIndex(jpeg, 0, nil))
        for (actual, expected) in zip(rgb(output, at: nearEdge), rgb(preview, at: nearEdge)) {
            XCTAssertEqual(actual, expected, accuracy: 7)
        }
    }

    func testMidtonesAffectBrightnessAndInvalidateColorCache() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root), renderer = RenderEngine.ImageRenderer()
        let position = CGPoint(x: 38, y: 48)
        var edits = PhotoAdjustments()
        edits[.contrast] = 6
        let reference = try await renderer.preview(source: source, edits: edits)
        edits[.midtones] = 60
        let raised = try await renderer.preview(source: source, edits: edits)
        edits[.midtones] = -60
        let lowered = try await renderer.preview(source: source, edits: edits)
        XCTAssertGreaterThan(rgb(raised, at: position)[0], rgb(reference, at: position)[0] + 10)
        XCTAssertLessThan(rgb(lowered, at: position)[0], rgb(reference, at: position)[0] - 10)
    }

    func testExportFormatsAndOptionalCaptureBanner() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root, withCaptureInfo: true)
        let renderer = RenderEngine.ImageRenderer()
        let formats = RenderEngine.ImageRenderer.exportFormats
        XCTAssertTrue(Set([PhotoExportFormat.jpeg, .png, .tiff]).isSubset(of: Set(formats)))
        for format in formats {
            var options = PhotoExportOptions()
            options.format = format
            let data = try await renderer.encode(source: source, edits: .init(), options: options)
            let encoded = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            XCTAssertEqual(CGImageSourceGetType(encoded) as String?, format.contentType.identifier, format.rawValue)
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(encoded, 0, nil))
            XCTAssertEqual(image.height, 100)
        }

        var banner = CaptureBannerOptions()
        banner.style = .dark
        banner.position = .top
        banner.showsDate = true
        let lines = ImageMetadata.captureBannerLines(source: source, options: banner)
        XCTAssertTrue(lines.contains { $0.contains("Canon EOS R5") && $0.contains("RF 50mm") })
        XCTAssertTrue(lines.contains { $0.contains("1/250") && $0.contains("ISO 100") })
        XCTAssertTrue(lines.contains { $0.contains("2026-12-08") })
        XCTAssertFalse(lines.contains { $0.contains("31.23") })
        let (preview, hasBanner) = try await renderer.exportPreview(source: source, edits: .init(), banner: banner)
        XCTAssertTrue(hasBanner)
        var options = PhotoExportOptions()
        options.format = .png
        options.metadataPolicy = .strip
        options.banner = banner
        let data = try await renderer.encode(source: source, edits: .init(), options: options)
        let encoded = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(encoded, 0, nil))
        XCTAssertEqual(image.width, 160)
        XCTAssertGreaterThan(image.height, 100)
        XCTAssertEqual(image.height, preview.height)
        XCTAssertLessThan(rgb(image, at: CGPoint(x: 4, y: image.height - 3)).max() ?? 255, 50)
        XCTAssertGreaterThan(rgb(image, at: CGPoint(x: 4, y: 10))[0], 100)
        let properties = CGImageSourceCopyPropertiesAtIndex(encoded, 0, nil) as? [String: Any]
        XCTAssertNil(properties?[kCGImagePropertyGPSDictionary as String])
    }

    func testBannerPreviewShowsSampleWhenPhotoLacksCaptureInformation() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root)
        let renderer = RenderEngine.ImageRenderer()
        let original = try await renderer.preview(source: source)
        var banner = CaptureBannerOptions()
        banner.style = .dark
        let (sample, hasCaptureInfo) = try await renderer.exportPreview(
            source: source, edits: .init(), banner: banner, emptyBannerText: "Banner Example"
        )
        XCTAssertFalse(hasCaptureInfo)
        XCTAssertGreaterThan(sample.height, original.height)
        XCTAssertLessThan(rgb(sample, at: CGPoint(x: 3, y: 2)).max() ?? 255, 50)

        var options = PhotoExportOptions()
        options.format = .png
        options.banner = banner
        let unlabelled = try await renderer.encode(source: source, edits: .init(), options: options)
        let imageSource = try XCTUnwrap(CGImageSourceCreateWithData(unlabelled as CFData, nil))
        let exported = try XCTUnwrap(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
        XCTAssertEqual(exported.height, original.height)

        banner.title = "Custom title"
        let (preview, hasTitle) = try await renderer.exportPreview(
            source: source, edits: .init(), banner: banner, emptyBannerText: "Banner Example"
        )
        XCTAssertTrue(hasTitle)
        XCTAssertGreaterThan(preview.height, original.height)
    }

    func testBrushMaskAndCloneAffectOnlyTargetAreas() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root), renderer = RenderEngine.ImageRenderer()
        let original = try await renderer.preview(source: source)
        var edits = PhotoAdjustments()
        var mask = PhotoMask(kind: .brush)
        let spot = PhotoPoint(0.28, 0.5)
        mask.strokes = [PhotoStroke(points: [spot, spot], size: 36, feather: 20)]
        mask.exposure = 45
        edits.masks = [mask]
        let adjusted = try await renderer.preview(source: source, edits: edits)
        let inside = CGPoint(x: 45, y: 50), outside = CGPoint(x: 118, y: 50)
        XCTAssertGreaterThan(rgb(adjusted, at: inside)[1], rgb(original, at: inside)[1] + 20)
        XCTAssertEqual(rgb(adjusted, at: outside), rgb(original, at: outside))

        edits.masks = []
        edits.retouches = [RetouchStroke(mode: .clone, stroke: mask.strokes[0], source: PhotoPoint(0.74, 0.5))]
        let cloned = try await renderer.preview(source: source, edits: edits)
        XCTAssertGreaterThan(rgb(cloned, at: inside)[2], rgb(original, at: inside)[2] + 25)
        XCTAssertEqual(rgb(cloned, at: outside), rgb(original, at: outside))
    }

    func testLuminanceColorAndSkySelectionsRender() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root), renderer = RenderEngine.ImageRenderer()
        let original = try await renderer.preview(source: source)
        let warm = CGPoint(x: 30, y: 75), cool = CGPoint(x: 130, y: 75)
        for kind in [MaskKind.luminance, .color, .sky] {
            var mask = PhotoMask(kind: kind)
            mask.low = 0; mask.high = 100; mask.exposure = 45
            mask.start = .init(0.19, 0.25)
            var edits = PhotoAdjustments()
            edits.masks = [mask]
            let result = try await renderer.preview(source: source, edits: edits)
            let target = kind == .sky ? cool : warm
            XCTAssertGreaterThan(rgb(result, at: target)[1], rgb(original, at: target)[1] + 5, "\(kind)")
        }
    }

    func testEffectsAndManualFocusAreOperational() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try fixture(root), renderer = RenderEngine.ImageRenderer()
        let original = try await renderer.preview(source: source)
        let edge = CGPoint(x: 81, y: 50)
        for shape in BokehShape.allCases {
            var edits = PhotoAdjustments()
            edits.lens.enabled = true
            edits.lens.amount = 55
            edits.lens.shape = shape
            edits.lens.focus = PhotoPoint(0.15, 0.5)
            edits.lens.start = 3; edits.lens.end = 35
            let result = try await renderer.preview(source: source, edits: edits)
            XCTAssertNotEqual(rgb(result, at: edge), rgb(original, at: edge), "\(shape)")
            let focus = CGPoint(x: 24, y: 50)
            XCTAssertEqual(rgb(result, at: focus), rgb(original, at: focus), "选中的焦点应保持清晰")
        }
        var edits = PhotoAdjustments()
        edits[.clarity] = 80
        edits[.texture] = 60
        edits[.noise] = 15
        edits[.colorNoise] = 30
        edits[.sharpness] = 20
        edits.chromaticCorrection = true
        let result = try await renderer.preview(source: source, edits: edits)
        XCTAssertNotEqual(rgb(result, at: edge), rgb(original, at: edge))
    }

    func testPortraitMasksKeepSkinAndEyesSeparateFromBackground() throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try fixture(root)
        let source = try XCTUnwrap(CIImage(contentsOf: url))
        let context = CIContext()
        let face = PortraitTools.Face(bounds: CGRect(x: 0.11, y: 0.18, width: 0.45, height: 0.68),
                                      eyes: [[CGPoint(x: 0.23, y: 0.59), CGPoint(x: 0.34, y: 0.59),
                                              CGPoint(x: 0.34, y: 0.70), CGPoint(x: 0.23, y: 0.70)]])
        var detections = 0
        let engine = PortraitTools { _ in detections += 1; return [face] }
        let baseline = try XCTUnwrap(context.createCGImage(source, from: source.extent))
        var edits = PhotoAdjustments()
        let cheek = CGPoint(x: 55, y: 43), eye = CGPoint(x: 46, y: 64), background = CGPoint(x: 125, y: 45)
        edits[portrait: .skinLight] = 100
        let skin = try engine.apply(to: source, edits: edits)
        let bright = try XCTUnwrap(context.createCGImage(skin, from: skin.extent))
        XCTAssertGreaterThan(rgb(bright, at: cheek)[0], rgb(baseline, at: cheek)[0] + 8)
        XCTAssertEqual(rgb(bright, at: eye), rgb(baseline, at: eye))
        XCTAssertEqual(rgb(bright, at: background), rgb(baseline, at: background))

        edits[portrait: .skinLight] = 0
        edits[portrait: .eyeLight] = 100
        let eyes = try engine.apply(to: source, edits: edits)
        let enhanced = try XCTUnwrap(context.createCGImage(eyes, from: eyes.extent))
        XCTAssertGreaterThan(rgb(enhanced, at: eye)[0], rgb(baseline, at: eye)[0] + 8)
        XCTAssertEqual(rgb(enhanced, at: cheek), rgb(baseline, at: cheek))
        XCTAssertEqual(detections, 1)
    }

    func testPortraitAdjustmentsSkipPhotosWithoutFacesAndSurviveRecipeRoundTrip() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let url = try fixture(root)
        var edits = PhotoAdjustments()
        XCTAssertFalse(edits.hasPortraitAdjustments)
        for control in PortraitControl.allCases { edits[portrait: control] = 80 }
        let restored = try JSONDecoder().decode(PhotoAdjustments.self, from: JSONEncoder().encode(edits))
        XCTAssertEqual(restored, edits)
        let renderer = RenderEngine.ImageRenderer()
        let original = try await renderer.preview(source: url)
        let edited = try await renderer.preview(source: url, edits: restored)
        let count = await renderer.detectedPortraitFaceCount(for: url)
        XCTAssertEqual(count, 0)
        for x in [20, 70, 90, 145] {
            let point = CGPoint(x: x, y: 50)
            for (first, second) in zip(rgb(original, at: point), rgb(edited, at: point)) {
                XCTAssertEqual(first, second, accuracy: 1)
            }
        }
    }

    func testNewSettingsSaveWithoutOverwritingLegacyRecipesOrNewerRevision() async throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let image = try fixture(root)
        let project = root.appendingPathComponent("project")
        let store = try FileAssetRepository(root: project)
        let asset = try await store.importFile(at: image, originalName: nil)
        let oldDirectory = project.appendingPathComponent("Recipes")
        try FileManager.default.createDirectory(at: oldDirectory, withIntermediateDirectories: true)
        let oldFile = oldDirectory.appendingPathComponent(asset.id.uuidString + ".json")
        let oldData = Data("legacy".utf8)
        try oldData.write(to: oldFile)
        var edits = PhotoAdjustments()
        edits[.shadows] = 42
        edits.preset = .cool
        var record = PhotoAdjustmentRecord(revision: 5, edits: edits)
        record.versions = [PhotoVersion(edits: edits)]
        try await store.saveAdjustments(record, for: asset.id)
        try await store.saveAdjustments(PhotoAdjustmentRecord(revision: 4), for: asset.id)
        let restarted = try FileAssetRepository(root: project)
        let reopened = try await restarted.loadAdjustments(for: asset.id)
        XCTAssertEqual(reopened, record)
        XCTAssertEqual(try Data(contentsOf: oldFile), oldData)
    }
}
