import Foundation
import CoreImage

// macOS only. Evaluate the app's actual renderer on aligned, color-managed pairs.
@main
struct FitStyle {
    static let context = CIContext(options: [.cacheIntermediates: false])
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func pixels(_ image: CIImage) -> [UInt8] {
        let stride = Int(image.extent.width) * 4
        var bytes = [UInt8](repeating: 0, count: stride * Int(image.extent.height))
        context.render(image, toBitmap: &bytes, rowBytes: stride, bounds: image.extent,
                       format: .RGBA8, colorSpace: space)
        return bytes
    }

    struct Pair {
        let source: CIImage
        let response: StyleResponse
        let target: [UInt8]

        init(_ original: String, _ result: String) throws {
            func read(_ path: String) throws -> CIImage {
                guard let im = CIImage(contentsOf: URL(fileURLWithPath: path),
                                       options: [.applyOrientationProperty: true]), !im.extent.isEmpty else {
                    throw EditError("图片读取失败，请检查文件路径和格式。")
                }
                return im
            }
            let input = try read(original)
            let output = try read(result)
            let rect = input.extent
            guard rect.size == output.extent.size else { throw EditError("原片与成片的显示尺寸必须一致。") }
            let scale = min(1, 192 / max(rect.width, rect.height))
            let bounds = CGRect(x: 0, y: 0, width: max(1, (rect.width * scale).rounded()),
                                height: max(1, (rect.height * scale).rounded()))
            func small(_ image: CIImage) throws -> CIImage {
                let t = CGAffineTransform(scaleX: bounds.width / rect.width, y: bounds.height / rect.height)
                    .translatedBy(x: -image.extent.minX, y: -image.extent.minY)
                guard let cg = context.createCGImage(image.clampedToExtent().transformed(by: t),
                                                     from: bounds, format: .RGBA8, colorSpace: space) else {
                    throw EditError("无法生成校准图。")
                }
                return CIImage(cgImage: cg)
            }
            guard let stats = StyleStatistics.analyze(input, context: context) else {
                throw EditError("原片没有有效像素。")
            }
            response = stats.response
            source = try small(input)
            target = pixels(try small(output))
            guard stride(from: 3, to: target.count, by: 4).allSatisfy({ target[$0] == 255 }) else {
                throw EditError("请使用无透明区域的照片。")
            }
        }

        func error(_ look: PhotoLook, _ p: [Double]) -> Double {
            let result = look.apply(to: source, response: response, recipe: (p[0], p[1], p[2], p[3], p[4]))
            let actual = pixels(result)
            var sum = 0
            for i in actual.indices where i % 4 != 3 {
                sum += abs(Int(actual[i]) - Int(target[i]))
            }
            return Double(sum) / Double(actual.count / 4 * 3)
        }
    }

    static func run() throws {
        var args = Array(CommandLine.arguments.dropFirst())
        let usage = EditError("用法  zsh Tools/FitStyle.command 鲜明 原片 成片 [更多原片 成片] [--check 验证原片 验证成片]")
        guard !args.isEmpty else { throw usage }
        let name = args.removeFirst()
        guard let preset = PhotoLook.Preset(rawValue: name), !preset.monochrome, preset != .standard else {
            throw EditError("请选择标准以外的彩色预设，黑白风格使用独立的渲染路径。")
        }
        let boundary = args.firstIndex(of: "--check") ?? args.count
        func load(_ paths: [String]) throws -> [Pair] {
            guard !paths.isEmpty, paths.count.isMultiple(of: 2) else { throw usage }
            return try stride(from: 0, to: paths.count, by: 2).map { i in
                try autoreleasepool { try Pair(paths[i], paths[i+1]) }
            }
        }
        let train = try load(Array(args.prefix(boundary)))
        let check = boundary == args.count ? [] : try load(Array(args.dropFirst(boundary + 1)))
        let style = PhotoLook(preset: preset)
        let r = style.recipe
        let original = [r.red, r.green, r.blue, r.contrast, r.chroma]
        func loss(_ pairs: [Pair], _ params: [Double]) -> Double {
            pairs.reduce(0) { total, pair in
                total + autoreleasepool { pair.error(style, params) }
            } / Double(pairs.count)
        }
        // Bounded coordinate descent on mean absolute sRGB error. Never train on check pairs.
        var best = original
        let initial = loss(train, best)
        var score = initial
        for step in [0.12, 0.06, 0.03, 0.015, 0.0075, 0.00375] {
            for _ in 0..<5 {
                let previous = score
                for axis in best.indices {
                    let center = best
                    for delta in [-step, step] {
                        var candidate = center
                        candidate[axis] += delta
                        guard abs(candidate[axis]) <= 0.75,
                              candidate.prefix(3).allSatisfy({ abs($0) + max(0, candidate[3]) <= 0.98 }) else { continue }
                        let value = loss(train, candidate)
                        if value < score { best = candidate; score = value }
                    }
                }
                if score == previous { break }
            }
        }
        print("风格 \(name)，拟合组数 \(train.count)，8 位 sRGB 通道平均绝对误差")
        print(String(format: "拟合前 %.4f，拟合后 %.4f", initial, score))
        print("候选参数（红、绿、蓝、对比度、饱和度）")
        print("(" + best.map { String(format: "%.5f", $0) }.joined(separator: ", ") + ")")
        if check.isEmpty {
            print("尚未用独立照片验证。")
        } else {
            let before = loss(check, original), after = loss(check, best)
            print(String(format: "验证组拟合前 %.4f，拟合后 %.4f", before, after))
            if after >= before { print("验证组没有改善，建议保留现有配方。") }
        }
    }

    static func main() {
        do { try run() }
        catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
}
