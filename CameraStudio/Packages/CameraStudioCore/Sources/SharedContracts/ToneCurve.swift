import Foundation

/// 曲线图和渲染共用软插值，输出被限制在相邻端点之间，避免极端曲线产生过冲。
public enum ToneCurve {
    public static let identity = [PhotoPoint(0, 0), PhotoPoint(1, 1)]
    public static let sdrHDRKey = "sdrHDR"
    public static let hdrHeadroom = 4.0
    public static let referenceWhitePosition = 0.5

    // 用平方映射把线性参考白 1 放在图表中央，整个范围共用一条曲线。
    public static func sdrHDRPosition(forLinearValue value: Double) -> Double {
        sqrt(value / hdrHeadroom)
    }

    public static func linearValue(atSDRHDRPosition position: Double) -> Double {
        position * position * hdrHeadroom
    }

    public static func samples(_ points: [PhotoPoint], count: Int) -> [Double] {
        guard count > 1, points.count >= 2, points.first?.x == 0, points.last?.x == 1,
              zip(points, points.dropFirst()).allSatisfy({ $1.x > $0.x }) else {
            return (0..<max(0, count)).map { Double($0) / Double(max(1, count - 1)) }
        }
        let slopes = zip(points, points.dropFirst()).map { ($1.y - $0.y) / ($1.x - $0.x) }
        var tangents = [slopes[0]]
        for index in 1..<(points.count - 1) {
            let a = slopes[index - 1], b = slopes[index]
            tangents.append(a * b <= 0 ? 0 : 2 / (1 / a + 1 / b))
        }
        tangents.append(slopes[slopes.count - 1])
        var segment = 0
        return (0..<count).map { index in
            let x = Double(index) / Double(count - 1)
            while segment + 1 < slopes.count, x > points[segment + 1].x { segment += 1 }
            let a = points[segment], b = points[segment + 1], width = b.x - a.x
            let t = (x - a.x) / width, t2 = t * t, t3 = t2 * t
            let left = (2 * t3 - 3 * t2 + 1) * a.y + (t3 - 2 * t2 + t) * tangents[segment] * width
            let right = (-2 * t3 + 3 * t2) * b.y + (t3 - t2) * tangents[segment + 1] * width
            return min(max(a.y, b.y), max(min(a.y, b.y), left + right))
        }
    }
}
