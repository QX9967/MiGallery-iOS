import CoreImage
import Foundation

/// Measurements of an sRGB reference frame. No image data is kept in the edit.
struct StyleStatistics: Equatable {
    let meanChroma: Double
    let blackPoint, whitePoint, tonalRange, highKey: Double
    let p02, p10, p25, p50, p75, p98: Double

    static func analyze(_ image: CIImage, context: CIContext) -> Self? {
        let rect = image.extent
        guard !rect.isEmpty, !rect.isInfinite, let rgb = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let scale = min(1, 256 / max(rect.width, rect.height))
        let width = max(1, Int((rect.width * scale).rounded()))
        let height = max(1, Int((rect.height * scale).rounded()))
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let transform = CGAffineTransform(scaleX: bounds.width / rect.width, y: bounds.height / rect.height)
            .translatedBy(x: -rect.minX, y: -rect.minY)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        context.render(image.clampedToExtent().transformed(by: transform), toBitmap: &pixels,
                       rowBytes: width * 4, bounds: bounds, format: .RGBA8, colorSpace: rgb)
        return Self(rgba: pixels)
    }

    // Premultiplied RGBA8. The fixed-point weights and the bin interpolation
    // are deliberately different from rounding the arithmetic mean of RGB.
    init?(rgba: [UInt8]) {
        guard rgba.count.isMultiple(of: 4) else { return nil }
        var bins = [Double](repeating: 0, count: 256)
        var chroma = 0.0
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = rgba[i], g = rgba[i+1], b = rgba[i+2]
            chroma += Double(max(r, g, b) - min(r, g, b))
            let sum = Int(rgba[i]) + Int(rgba[i+1]) + Int(rgba[i+2])
            bins[(341 * sum + 512) >> 10] += Double(rgba[i+3])
        }
        let total = bins.reduce(0, +)
        guard total > 0 else { return nil }
        meanChroma = chroma / total
        func percentile(_ q: Double) -> Double {
            let target = total * q
            var before = 0.0
            for (i, weight) in bins.enumerated() where weight > 0 {
                if before + weight >= target {
                    return (Double(i) + (target - before) / weight) / 256
                }
                before += weight
            }
            return 1
        }
        var light = 0.0, dark = 0.0
        for (i, weight) in bins.enumerated() where weight > 0 {
            light += weight / total * log(Double(i + 1) / 255)
            dark += weight / total * log(Double(256 - i) / 255)
        }
        tonalRange = exp(light)
        highKey = exp(dark)
        let z = percentile(0.001)
        blackPoint = 0.85 * z * (1 - 0.65 * sqrt(z))
        whitePoint = percentile(1)
        p02 = percentile(0.02)
        p10 = percentile(0.10)
        p25 = percentile(0.25)
        p50 = percentile(0.50)
        p75 = percentile(0.75)
        p98 = percentile(0.98)
    }

    // Local tuning, independent of the measured statistics. Reduce aggressive
    // pushes toward an already occupied end of the range, never auto-expose.
    var response: StyleResponse {
        func unit(_ n: Double) -> Double { min(1, max(0, n)) }
        let shadows = unit((0.22 - p10) / 0.22)
        let highlights = unit((p98 - 0.80) / 0.20)
        let wide = unit((p98 - p02 - 0.65) / 0.35)
        return StyleResponse(lighten: 1 - 0.4 * highlights * unit(1 - highKey),
                             darken: 1 - 0.4 * shadows * unit(1 - tonalRange),
                             contrast: 1 - 0.5 * wide)
    }
}
