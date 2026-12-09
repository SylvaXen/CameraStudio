import CoreGraphics
import CoreImage
import CoreText
import Foundation
import SharedContracts

enum CaptureBannerRenderer {
    static func apply(to image: CIImage, lines: [String], options: CaptureBannerOptions,
                      colorSpace: CGColorSpace) throws -> CIImage {
        guard !lines.isEmpty else { return image }
        let bounds = image.extent
        let width = Int(bounds.width.rounded())
        let compact = options.style == .minimal
        let dark = options.style == .dark
        let fontSize = CGFloat(width) * (compact ? 0.021 : 0.025)
        let padding = fontSize * (compact ? 0.74 : 1.05)
        let spacing = fontSize * 1.42
        let height = max(1, Int(ceil(padding * 2 + spacing * CGFloat(lines.count))))
        guard width > 0, let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw StudioError.photoEncodingFailed
        }
        let paper = CGColor(gray: dark ? 0.10 : (compact ? 0.93 : 0.98), alpha: 1)
        let ink = CGColor(gray: dark ? 0.94 : 0.15, alpha: 1)
        canvas.setFillColor(paper)
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let detailFont = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
        let headingFont = CTFontCreateUIFontForLanguage(.emphasizedSystem, fontSize * 1.10, nil)
        canvas.textMatrix = .identity
        for (index, text) in lines.enumerated() {
            guard let font = (index == 0 && !compact ? headingFont : detailFont) else { continue }
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            let marker = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
            let availableWidth = Double(width) - 2 * padding
            let visible = CTLineGetTypographicBounds(line, nil, nil, nil) > availableWidth
                ? CTLineCreateTruncatedLine(line, availableWidth, .end, marker) ?? marker : line
            let lineWidth = CTLineGetTypographicBounds(visible, nil, nil, nil)
            canvas.textPosition = CGPoint(x: compact ? padding : (Double(width) - lineWidth) / 2,
                y: CGFloat(height) - padding - fontSize - CGFloat(index) * spacing)
            CTLineDraw(visible, canvas)
        }
        guard let stripe = canvas.makeImage() else { throw StudioError.photoEncodingFailed }

        // 把横幅接到照片画幅外侧，不遮盖照片，也不改动项目原图或编辑参数。
        let photo = image.transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
        let banner = CIImage(cgImage: stripe)
        if options.position == .top {
            return banner.transformed(by: CGAffineTransform(translationX: 0, y: bounds.height)).composited(over: photo)
        }
        return photo.transformed(by: CGAffineTransform(translationX: 0, y: CGFloat(height))).composited(over: banner)
    }
}
