import SwiftUI
import SharedContracts

enum CanvasZoom {
    static let stops: [CGFloat] = [0.125, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4, 6, 8]

    static func bounded(_ scale: CGFloat) -> CGFloat {
        min(stops.last ?? 8, max(stops.first ?? 0.125, scale))
    }

    static func step(from scale: CGFloat, increasing: Bool) -> CGFloat? {
        if increasing { return stops.first { $0 > scale + 0.0001 } }
        return stops.last { $0 < scale - 0.0001 }
    }
}

/// 缩放与平移只改变照片在窗口中的显示比例。
struct EditorCanvas: View {
    @Environment(\.studioLanguage) private var l
    @Environment(\.colorScheme) private var scheme
    private var palette: StudioPalette { StudioPalette(scheme: scheme) }
    let image: CGImage?
    let isLoading: Bool
    let showsRulers: Bool
    let imagePixelSize: CGSize?
    let previewsRetouchBrushSize: Bool
    let open: () -> Void
    @Binding var zoom: CGFloat
    @Binding var displayedScale: CGFloat?
    let model: WorkbenchModel
    @State private var offset = CGSize.zero
    @GestureState private var drag = CGSize.zero
    @GestureState private var magnification: CGFloat = 1

    var body: some View {
        GeometryReader { geometry in
            let ruler: CGFloat = showsRulers ? 22 : 0
            let viewport = CGSize(width: max(1, geometry.size.width - ruler), height: max(1, geometry.size.height - ruler))
            let fit = fittedSize(in: viewport)
            let scale = model.canvasInput == nil ? CanvasZoom.bounded(zoom * magnification) : 1
            let size = CGSize(width: fit.width * scale, height: fit.height * scale)
            let pan = model.canvasInput == nil ? clamped(
                CGSize(width: offset.width + drag.width, height: offset.height + drag.height),
                image: size, viewport: viewport
            ) : .zero
            let pixels = imagePixelSize ?? .zero
            // 界面显示实际画布尺寸与照片像素尺寸的比例，随窗口和捏合手势更新。
            let ratio: CGFloat? = pixels.width > 0 && size.width > 0 ? size.width / pixels.width : nil
            VStack(spacing: 0) {
                if showsRulers {
                    HStack(spacing: 0) {
                        palette.toolbar
                            .overlay { Text("px").font(.system(size: 8)).foregroundStyle(.secondary) }
                            .frame(width: ruler)
                        CanvasRuler(horizontal: true, origin: (viewport.width - size.width) / 2 + pan.width,
                                    pointsPerPixel: pixels.width > 0 ? size.width / pixels.width : 0)
                    }.frame(height: ruler)
                }
                HStack(spacing: 0) {
                    if showsRulers {
                        CanvasRuler(horizontal: false, origin: (viewport.height - size.height) / 2 + pan.height,
                                    pointsPerPixel: pixels.height > 0 ? size.height / pixels.height : 0)
                            .frame(width: ruler)
                    }
                    canvas(viewport: viewport, size: size, pan: pan, fit: fit)
                }
            }
            .onChange(of: ratio, initial: true) { _, value in displayedScale = value }
        }
    }

    private func fittedSize(in viewport: CGSize) -> CGSize {
        guard let image else { return .zero }
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let inset: CGFloat = viewport.width < 500 ? 24 : 64
        let fit = min(max(1, viewport.width - inset) / width, max(1, viewport.height - inset) / height)
        return CGSize(width: width * fit, height: height * fit)
    }

    private func canvas(viewport: CGSize, size: CGSize, pan: CGSize, fit: CGSize) -> some View {
        ZStack {
            palette.canvas
            if let image {
                Image(decorative: image, scale: 1)
                    .allowedDynamicRange(image.bitmapInfo.contains(.floatComponents) ? .high : .standard)
                    .resizable()
                    .frame(width: size.width, height: size.height)
                    .shadow(color: .black.opacity(0.5), radius: 14, y: 5)
                    .offset(pan)
                if let input = model.canvasInput, !isLoading || input == .crop {
                    PhotoCanvasOverlay(input: input, crop: model.draftCrop, brushSize: model.brushSize,
                        previewsRetouchBrushSize: previewsRetouchBrushSize,
                        visibleStrokes: model.showOverlay && model.tool == .retouch ? model.edits.retouches.map(\.stroke) : [],
                        samplePoints: [model.retouchSource, model.edits.pointColor.sample, model.edits.lens.focus].compactMap { $0 },
                        finish: model.finishDrawing)
                        .frame(width: size.width, height: size.height).id(input)
                        .allowsHitTesting(!isLoading)
                }
            } else if !isLoading {
                VStack(spacing: 16) {
                    Image(systemName: "camera.aperture").font(.system(size: 45, weight: .ultraLight)).foregroundStyle(.secondary)
                    Text(l.text("从一张照片开始")).font(.title2.weight(.light))
                    Button(l.text("打开图片…"), action: open).buttonStyle(.borderedProminent)
                }
            }
            if isLoading {
                VStack { HStack { Spacer(); ProgressView().controlSize(.small).padding(16) }; Spacer() }
            }
        }
        .frame(width: viewport.width, height: viewport.height).clipped()
        .contentShape(Rectangle())
        .gesture(DragGesture().updating($drag) { value, state, _ in
            if zoom > 1 { state = value.translation }
        }.onEnded { value in
            guard image != nil, zoom > 1 else { offset = .zero; return }
            offset = clamped(CGSize(width: offset.width + value.translation.width, height: offset.height + value.translation.height),
                             image: CGSize(width: fit.width * zoom, height: fit.height * zoom), viewport: viewport)
        }, including: model.canvasInput == nil ? .all : .subviews)
        .simultaneousGesture(MagnificationGesture().updating($magnification) { value, state, _ in state = value }
            .onEnded { zoom = CanvasZoom.bounded(zoom * $0) }, including: model.canvasInput == nil ? .all : .subviews)
        .onTapGesture(count: 2) { if model.canvasInput == nil { zoom = zoom == 1 ? 2 : 1 } }
        .onChange(of: zoom) { _, value in if value == 1 { offset = .zero } }
    }

    private func clamped(_ proposed: CGSize, image: CGSize, viewport: CGSize) -> CGSize {
        let x = max(0, (image.width - viewport.width) / 2), y = max(0, (image.height - viewport.height) / 2)
        return CGSize(width: min(x, max(-x, proposed.width)), height: min(y, max(-y, proposed.height)))
    }
}
