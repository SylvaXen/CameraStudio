import SwiftUI
import SharedContracts

/// 在照片自身的坐标系收集笔划，不受工作区标尺或左右面板位置影响。
struct PhotoCanvasOverlay: View {
    let input: WorkbenchModel.CanvasInput
    let crop: PhotoCrop
    let brushSize: Double
    let previewsRetouchBrushSize: Bool
    let visibleStrokes: [PhotoStroke]
    let samplePoints: [PhotoPoint]
    let finish: ([PhotoPoint], WorkbenchModel.CanvasInput) -> Void
    @State private var points: [PhotoPoint] = []
    @State private var hoverPoint: PhotoPoint?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            Canvas { context, size in
                if input == .crop { drawCrop(context, size: size) }
                else {
                    for stroke in visibleStrokes { drawStroke(stroke.points, width: stroke.size, in: context, size: size) }
                    for point in samplePoints {
                        let center = position(point, size: size)
                        let dot = CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12)
                        context.stroke(Path(ellipseIn: dot), with: .color(.yellow), lineWidth: 1.5)
                    }
                    if !points.isEmpty { drawStroke(points, width: brushSize, in: context, size: size) }
                    if input == .retouch {
                        // 滑块操作期间在照片中心显示范围，回到照片上后随指针或笔尖移动。
                        let center = previewsRetouchBrushSize ? PhotoPoint(0.5, 0.5) : points.last ?? hoverPoint
                        if let center { drawBrushOutline(at: center, in: context, size: size) }
                    }
                }
            }.frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let point = normalize(value.location, size: size)
                    if let last = points.last, hypot(point.x - last.x, point.y - last.y) < 0.004 { return }
                    if points.count < 512 { points.append(point) }
                }.onEnded { value in
                    let last = normalize(value.location, size: size)
                    finish(points + [last], input)
                    points.removeAll()
                })
                .onContinuousHover { phase in
                    guard input == .retouch else { return }
                    switch phase {
                    case .active(let location): hoverPoint = normalize(location, size: size)
                    case .ended: hoverPoint = nil
                    }
                }
        }.onChange(of: input) { _, _ in points.removeAll() }
    }

    private func drawBrushOutline(at point: PhotoPoint, in context: GraphicsContext, size: CGSize) {
        let center = position(point, size: size)
        let diameter = brushDiameter(brushSize, size: size)
        let circle = Path(ellipseIn: CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2,
                                            width: diameter, height: diameter))
        context.stroke(circle, with: .color(.black.opacity(0.85)), lineWidth: 2.5)
        context.stroke(circle, with: .color(.white), lineWidth: 1)
    }

    private func brushDiameter(_ width: Double, size: CGSize) -> CGFloat {
        max(3, min(size.width, size.height) * width / 110)
    }

    private func drawStroke(_ points: [PhotoPoint], width: Double, in context: GraphicsContext, size: CGSize) {
        let mapped = points.map { position($0, size: size) }
        let line = [.retouch, .mask, .refine].contains(input) ? brushDiameter(width, size: size) : 5
        if mapped.count == 1, let p = mapped.first {
            context.fill(Path(ellipseIn: CGRect(x: p.x - line / 2, y: p.y - line / 2, width: line, height: line)),
                         with: .color(Color.orange.opacity(0.4)))
        } else {
            let path = Path { $0.addLines(mapped) }
            context.stroke(path, with: .color(Color.orange.opacity(0.38)),
                           style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
        }
    }

    private func drawCrop(_ context: GraphicsContext, size: CGSize) {
        let rect: CGRect
        if let a = points.first, let b = points.last, points.count > 1 {
            let p = position(a, size: size), q = position(b, size: size)
            rect = CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(p.x - q.x), height: abs(p.y - q.y))
        } else {
            rect = CGRect(x: crop.x * size.width, y: crop.y * size.height,
                          width: crop.width * size.width, height: crop.height * size.height)
        }
        let outside = Path { path in path.addRect(CGRect(origin: .zero, size: size)); path.addRect(rect) }
        context.fill(outside, with: .color(.black.opacity(0.57)), style: FillStyle(eoFill: true))
        let grid = Path { path in
            path.addRect(rect)
            for index in 1...2 {
                let x = rect.minX + rect.width * Double(index) / 3, y = rect.minY + rect.height * Double(index) / 3
                path.move(to: CGPoint(x: x, y: rect.minY)); path.addLine(to: CGPoint(x: x, y: rect.maxY))
                path.move(to: CGPoint(x: rect.minX, y: y)); path.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
        }
        context.stroke(grid, with: .color(.white.opacity(0.88)), lineWidth: 1)
    }

    private func normalize(_ point: CGPoint, size: CGSize) -> PhotoPoint {
        PhotoPoint(min(1, max(0, point.x / max(1, size.width))),
                   min(1, max(0, point.y / max(1, size.height))))
    }
    private func position(_ point: PhotoPoint, size: CGSize) -> CGPoint {
        CGPoint(x: point.x * size.width, y: point.y * size.height)
    }
}
