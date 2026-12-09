import XCTest
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import SharedContracts
import MetadataEngine
import RenderEngine
import Infrastructure

@MainActor
final class MetadataTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    /// 写入真实 JPEG 标签再读回，避免仅测试内存字典而遗漏 ImageIO 编解码行为。
    private func fixture(_ root: URL, hasMetadata: Bool = true) throws -> URL {
        let url = root.appendingPathComponent("metadata.jpg")
        let context = try XCTUnwrap(CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.3, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))
        let properties: [CFString: Any] = hasMetadata ? [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Test Camera", kCGImagePropertyTIFFModel: "Model 1",
                kCGImagePropertyTIFFArtist: "Photographer", kCGImagePropertyTIFFCopyright: "Copyright 2026"],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:12:07 20:30:15",
                kCGImagePropertyExifOffsetTimeOriginal: "+08:00",
                kCGImagePropertyExifExposureTime: 0.008, kCGImagePropertyExifFNumber: 2.8,
                kCGImagePropertyExifISOSpeedRatings: [400], kCGImagePropertyExifFocalLength: 50,
                kCGImagePropertyExifLensModel: "50mm F2.8", kCGImagePropertyExifBodySerialNumber: "BODY123",
                kCGImagePropertyExifPixelXDimension: 80, kCGImagePropertyExifPixelYDimension: 40,
                kCGImagePropertyExifMakerNote: Data([1, 2, 3, 4])
            ],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 31.2, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 121.5, kCGImagePropertyGPSLongitudeRef: "E",
                kCGImagePropertyGPSAltitude: 10.0, kCGImagePropertyGPSAltitudeRef: 0],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCKeywords: ["studio", "portrait"],
                kCGImagePropertyIPTCCaptionAbstract: "Test caption"]
        ] : [:]
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }
    private func properties(_ data: Data) throws -> [String: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
    }

    func testImportPersistsSearchableMetadataAndRestoresIt() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let input = try fixture(root)
        let repository = try FileAssetRepository(root: root.appendingPathComponent("Project"))
        let asset = try await repository.importFile(at: input, originalName: nil)
        let metadata = try XCTUnwrap(asset.metadata)
        let fields = metadata.sections.flatMap(\.fields)
        XCTAssertEqual(fields.first { $0.key == "Model" }?.value, "Model 1")
        XCTAssertEqual(fields.first { $0.key == "ExposureTime" }?.value, "1/125 秒")
        XCTAssertEqual(fields.first { $0.key == "FNumber" }?.value, "f/2.8")
        XCTAssertEqual(fields.first { $0.key == "ISOSpeedRatings" }?.value, "400")
        XCTAssertEqual(fields.first { $0.key == "DateTimeOriginal" }?.value, "2026:12:07 20:30:15")
        XCTAssertEqual(fields.first { $0.key == "OffsetTimeOriginal" }?.value, "+08:00")
        XCTAssertTrue(metadata.sections.contains { $0.name == "GPS 定位" })
        let restarted = try FileAssetRepository(root: root.appendingPathComponent("Project"))
        let assets = await restarted.assets()
        XCTAssertEqual(assets.first?.metadata, metadata)
    }

    func testLegacyManifestBackfillsMetadataWithoutChangingOriginal() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let input = try fixture(root)
        let project = root.appendingPathComponent("Project")
        let repository = try FileAssetRepository(root: project)
        let asset = try await repository.importFile(at: input, originalName: nil)
        let original = try await repository.originalURL(for: asset)
        let before = try Data(contentsOf: original)
        let index = project.appendingPathComponent("Database/project.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: Any])
        var assets = try XCTUnwrap(json["assets"] as? [[String: Any]])
        assets[0].removeValue(forKey: "metadata"); json["assets"] = assets
        try JSONSerialization.data(withJSONObject: json).write(to: index, options: .atomic)
        let restored = try FileAssetRepository(root: project)
        let reloaded = await restored.assets()
        XCTAssertNotNil(reloaded.first?.metadata)
        XCTAssertEqual(before, try Data(contentsOf: original))
        let disk = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: Any])
        XCTAssertNotNil((disk["assets"] as? [[String: Any]])?.first?["metadata"])
    }

    func testExportPreservesStandardTagsAndNormalizesOrientation() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let input = try fixture(root)
        let renderer = ImageRenderer()
        let data = try await renderer.jpeg(source: input, metadataPolicy: .preserve)
        let output = try properties(data)
        let exif = try XCTUnwrap(output[kCGImagePropertyExifDictionary as String] as? [String: Any])
        let tiff = try XCTUnwrap(output[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
        XCTAssertEqual(exif[kCGImagePropertyExifDateTimeOriginal as String] as? String, "2026:12:07 20:30:15")
        XCTAssertEqual(exif[kCGImagePropertyExifOffsetTimeOriginal as String] as? String, "+08:00")
        XCTAssertEqual(exif[kCGImagePropertyExifExposureTime as String] as? Double ?? 0, 0.008, accuracy: 0.00001)
        XCTAssertEqual(exif[kCGImagePropertyExifLensModel as String] as? String, "50mm F2.8")
        XCTAssertEqual(tiff[kCGImagePropertyTIFFCopyright as String] as? String, "Copyright 2026")
        XCTAssertNotNil(output[kCGImagePropertyGPSDictionary as String])
        XCTAssertNotNil(output[kCGImagePropertyIPTCDictionary as String])
        XCTAssertNil(exif[kCGImagePropertyExifMakerNote as String])
        XCTAssertEqual(output[kCGImagePropertyOrientation as String] as? Int, 1)
        XCTAssertEqual(output[kCGImagePropertyPixelWidth as String] as? Int, 40)
        XCTAssertEqual(output[kCGImagePropertyPixelHeight as String] as? Int, 80)
        XCTAssertEqual(exif[kCGImagePropertyExifPixelXDimension as String] as? Int, 40)
        XCTAssertEqual(exif[kCGImagePropertyExifPixelYDimension as String] as? Int, 80)
        XCTAssertEqual(exif[kCGImagePropertyExifColorSpace as String] as? Int, 1)
    }

    func testExportMetadataRemovalPolicies() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let input = try fixture(root)
        let renderer = ImageRenderer()
        let noGPS = try properties(await renderer.jpeg(source: input, metadataPolicy: .removeGPS))
        XCTAssertNil(noGPS[kCGImagePropertyGPSDictionary as String])
        XCTAssertNotNil(noGPS[kCGImagePropertyExifDictionary as String])
        XCTAssertNotNil(noGPS[kCGImagePropertyIPTCDictionary as String])
        let stripped = try properties(await renderer.jpeg(source: input, metadataPolicy: .strip))
        XCTAssertNil(stripped[kCGImagePropertyGPSDictionary as String])
        XCTAssertNil(stripped[kCGImagePropertyIPTCDictionary as String])
        let exif = stripped[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let tiff = stripped[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        XCTAssertNil(exif?[kCGImagePropertyExifDateTimeOriginal as String])
        XCTAssertNil(exif?[kCGImagePropertyExifBodySerialNumber as String])
        XCTAssertNil(tiff?[kCGImagePropertyTIFFMake as String])
        XCTAssertNil(tiff?[kCGImagePropertyTIFFArtist as String])
        XCTAssertEqual(stripped[kCGImagePropertyPixelWidth as String] as? Int, 40)
    }

    func testImageWithoutExifStillImportsAndExports() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let input = try fixture(root, hasMetadata: false)
        let metadata = try ImageMetadata.read(at: input)
        XCTAssertTrue(metadata.sections.contains { $0.name == "文件" })
        let renderer = ImageRenderer()
        let output = try properties(await renderer.jpeg(source: input))
        XCTAssertEqual(output[kCGImagePropertyPixelWidth as String] as? Int, 80)
    }
}
