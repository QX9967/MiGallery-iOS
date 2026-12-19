@preconcurrency import AVFoundation
@preconcurrency import Photos
import CoreImage
import ImageIO
import CoreText

struct EditError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

private extension CIImage {
    func blended(with result: CIImage, amount: Double) -> CIImage {
        guard amount > 0 else { return self }
        guard amount < 1 else { return result }
        return applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: result, kCIInputTimeKey: amount
        ]).cropped(to: extent)
    }
}

extension PhotoLook {
    // Core Image does not expose the Photos app's photographic style recipes.
    typealias Recipe = (red: Double, green: Double, blue: Double, contrast: Double, chroma: Double)
    var recipe: Recipe {
        switch preset {
        case .coolRose:    return ( 0.08, -0.10,  0.21,  0.10, -0.04)
        case .neutral:     return (-0.04, -0.02,  0.00, -0.12, -0.17)
        case .roseGold:    return ( 0.26,  0.01, -0.07, -0.08,  0.06)
        case .gold:        return ( 0.21,  0.10, -0.22,  0.04,  0.09)
        case .amber:       return ( 0.22, -0.04, -0.32,  0.11,  0.06)
        case .standard:    return ( 0,     0,     0,     0,     0)
        case .vivid:       return (-0.02,  0.02,  0.06,  0.36,  0.25)
        case .natural:     return ( 0.09,  0.09,  0.05, -0.06, -0.07)
        case .luminous:    return ( 0.24,  0.23,  0.15,  0.15,  0.14)
        case .dramatic:    return (-0.24, -0.20, -0.14,  0.56, -0.20)
        case .quiet:       return (-0.23, -0.04,  0.08,  0.08, -0.25)
        case .cozy:        return ( 0.24,  0.04, -0.16, -0.25, -0.12)
        case .ethereal:    return ( 0.24,  0.30,  0.38, -0.32, -0.22)
        case .darkMono:    return (-0.32, -0.32, -0.32,  0,     0)
        case .contrastMono: return ( 0,     0,     0,     0,     0)
        }
    }

    func apply(to input: CIImage, response: StyleResponse?, recipe override: Recipe? = nil) -> CIImage {
        guard !isNeutral else { return input }
        let base = override ?? recipe
        // Attenuate the common luminance shift, keeping the differences between
        // the three channel biases intact so the cast does not change hue.
        let common = (base.red + base.green + base.blue) / 3
        let shift = common + Double(tone) * 0.0065
        let strength = shift > 0 ? response?.lighten : response?.darken
        let offset = shift * (strength ?? 1) - common
        let contrast = preset.monochrome ? 0.45 * Double(color) / 100 : base.contrast
        let b = contrast > 0 ? contrast * (response?.contrast ?? 1) : contrast
        let chroma = Double(color) / 100
        let saturation = 1 + base.chroma + chroma * (chroma < 0 ? 1 + base.chroma : 0.72)
        // Work in perceptual RGB. The curve x + x(1-x)(a + b(2x-1)) anchors
        // black and white. Limit its slope so extreme settings stay monotonic.
        func curve(_ bias: Double) -> CIVector {
            let limit = 0.98 - max(0, b)
            let a = min(limit, max(-limit, bias + offset))
            return CIVector(x: 0, y: 1 + a - b, z: 3 * b - a, w: -2 * b)
        }
        var image = input
        if preset.monochrome {
            image = input.applyingFilter(preset == .darkMono ? "CIPhotoEffectMono" : "CIPhotoEffectNoir")
        }
        image = image.applyingFilter("CILinearToSRGBToneCurve")
            .applyingFilter("CIColorPolynomial", parameters: [
                "inputRedCoefficients": curve(base.red), "inputGreenCoefficients": curve(base.green),
                "inputBlueCoefficients": curve(base.blue)
            ])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: preset.monochrome ? 0 : saturation])
            .applyingFilter("CISRGBToneCurveToLinear")
        return input.blended(with: image, amount: Double(intensity) / 100)
    }
}

extension AutomaticCorrection {
    private static let analysisContext = CIContext(options: [.cacheIntermediates: false])

    static func analyze(_ image: CIImage) -> AutomaticCorrection? {
        let filters = image.autoAdjustmentFilters(options: [
            .enhance: true, .redEye: false, .crop: false, .level: false, .features: []
        ])
        // Keep only frame-independent color corrections, never geometry or face edits.
        var steps = filters.compactMap { filter -> Step? in
            func number(_ key: String, default fallback: Double = 0) -> Double {
                guard filter.inputKeys.contains(key) else { return fallback }
                return (filter.value(forKey: key) as? NSNumber)?.doubleValue ?? fallback
            }
            switch filter.name {
            case "CIVibrance": return .vibrance(number("inputAmount"))
            case "CIExposureAdjust": return .exposure(number("inputEV"))
            case "CIHighlightShadowAdjust":
                return .lighting(highlights: number("inputHighlightAmount", default: 1),
                                 shadows: number("inputShadowAmount"), radius: number("inputRadius"))
            case "CIToneCurve":
                let points = (0...4).compactMap { (filter.value(forKey: "inputPoint\($0)") as? CIVector)?.cgPointValue }
                return points.count == 5 ? .curve(points) : nil
            default: return nil
            }
        }
        // System suggestions may be empty or nearly neutral. Measure their
        // result once, then finish with a bounded curve in perceptual RGB.
        if var stats = StyleStatistics.analyze(image, context: analysisContext) {
            // Avoid stretching an almost uniform histogram. Reject recommendations
            // that push an already dark/bright scene further from the midtones.
            if stats.p98 - stats.p02 > 0.08, !steps.isEmpty,
               let suggested = StyleStatistics.analyze(AutomaticCorrection(steps: steps).apply(to: image),
                                                       context: analysisContext),
               abs(suggested.p50 - stats.p50) < 0.18,
               abs(suggested.p50 - 0.5) <= abs(stats.p50 - 0.5) + 0.02 {
                stats = suggested
            } else {
                steps.removeAll()
            }
            let middle = 0.6 * stats.p50 + 0.4 * (1 + stats.tonalRange - stats.highKey) / 2
            // Center the S-curve at the measured midtone, otherwise contrast
            // can cancel the exposure correction in low-key or high-key images.
            let contrast = max(0.12, min(0.42, 0.60 - 0.52 * (stats.p98 - stats.p02))) * (1 - abs(middle - 0.5))
            let limit = 0.96 - contrast
            let shift = max(-limit, min(limit, (0.55 - middle) * 1.45 - contrast * (2 * middle - 1)))
            steps.append(.adaptiveTone(shift: shift, contrast: contrast))
            steps.append(.vibrance(0.22))
        }
        return steps.isEmpty ? nil : AutomaticCorrection(steps: steps)
    }

    func apply(to input: CIImage) -> CIImage {
        guard intensity > 0 else { return input }
        var image = input
        for step in steps {
            switch step {
            case .adaptiveTone(let shift, let contrast):
                let curve = CIVector(x: 0, y: 1 + shift - contrast, z: 3 * contrast - shift, w: -2 * contrast)
                image = image.applyingFilter("CILinearToSRGBToneCurve")
                    .applyingFilter("CIColorPolynomial", parameters: [
                        "inputRedCoefficients": curve, "inputGreenCoefficients": curve,
                        "inputBlueCoefficients": curve])
                    .applyingFilter("CISRGBToneCurveToLinear")
            case .vibrance(let amount):
                image = image.applyingFilter("CIVibrance", parameters: ["inputAmount": amount])
            case .exposure(let ev):
                image = image.applyingFilter("CIExposureAdjust", parameters: ["inputEV": ev])
            case .lighting(let highlights, let shadows, let radius):
                image = image.applyingFilter("CIHighlightShadowAdjust", parameters: [
                    "inputHighlightAmount": highlights, "inputShadowAmount": shadows, "inputRadius": radius])
            case .curve(let points):
                let values = Dictionary(uniqueKeysWithValues: points.enumerated().map {
                    ("inputPoint\($0.offset)", CIVector(cgPoint: $0.element))
                })
                image = image.applyingFilter("CIToneCurve", parameters: values)
            }
        }
        return input.blended(with: image.cropped(to: input.extent), amount: intensity)
    }
}

extension MediaAdjustments {
    func orientedSize(_ size: CGSize) -> CGSize {
        turns % 2 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    func videoSize(_ original: CGSize) -> CGSize {
        let crop = cropRect(CGRect(origin: .zero, size: orientedSize(original)))
        let scale = maxSide > 0 ? min(1, Double(maxSide) / max(1, crop.width, crop.height)) : 1
        return CGSize(width: max(2, floor(crop.width * scale / 2) * 2),
                      height: max(2, floor(crop.height * scale / 2) * 2))
    }

    private func straighten(_ input: CIImage) -> CIImage {
        var result = input.oriented([.up, .left, .down, .right][turns % 4])
        if mirrored { result = result.oriented(.upMirrored) }
        let b = result.extent
        if rotation != 0 {
            let angle = -rotation * .pi / 180
            let scale = abs(cos(angle)) + abs(sin(angle)) * max(b.width / b.height, b.height / b.width)
            let t = CGAffineTransform(translationX: b.midX, y: b.midY)
                .rotated(by: angle).scaledBy(x: scale, y: scale).translatedBy(x: -b.midX, y: -b.midY)
            result = result.clampedToExtent().transformed(by: t).cropped(to: b)
        }
        if keystoneX != 0 || keystoneY != 0 {
            let top = max(0, keystoneY) * b.width, bottom = max(0, -keystoneY) * b.width
            let left = max(0, keystoneX) * b.height, right = max(0, -keystoneX) * b.height
            let corrected = result.applyingFilter("CIPerspectiveCorrection", parameters: [
                "inputTopLeft": CIVector(x: b.minX + top, y: b.maxY - left),
                "inputTopRight": CIVector(x: b.maxX - top, y: b.maxY - right),
                "inputBottomLeft": CIVector(x: b.minX + bottom, y: b.minY + left),
                "inputBottomRight": CIVector(x: b.maxX - bottom, y: b.minY + right)
            ])
            let r = corrected.extent
            if !r.isEmpty {
                let t = CGAffineTransform(translationX: b.minX, y: b.minY)
                    .scaledBy(x: b.width / r.width, y: b.height / r.height).translatedBy(x: -r.minX, y: -r.minY)
                result = corrected.transformed(by: t).cropped(to: b)
            }
        }
        return result
    }

    private func finish(_ input: CIImage) -> CIImage {
        let size = input.extent.size
        var image = automatic?.apply(to: input) ?? input
        if exposure != 0 { image = image.applyingFilter("CIExposureAdjust", parameters: ["inputEV": exposure]) }
        if brilliance != 0 {
            // Lift lower midtones and gently compress highlights, with the inverse for negative values.
            image = image.applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0),
                "inputPoint1": CIVector(x: 0.25, y: 0.25 + 0.10 * brilliance),
                "inputPoint2": CIVector(x: 0.50, y: 0.50 + 0.08 * brilliance),
                "inputPoint3": CIVector(x: 0.75, y: 0.75 - 0.02 * brilliance),
                "inputPoint4": CIVector(x: 1, y: 1)
            ]).applyingFilter("CIVibrance", parameters: ["inputAmount": 0.22 * brilliance])
        }
        if highlights < 0 || shadows != 0 {
            image = image.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": 1 + min(0, highlights), "inputShadowAmount": shadows])
        }
        if highlights > 0 {
            // CIHighlightShadowAdjust tops out at neutral. Lift the upper range in linear RGB.
            let lift = 0.9 * highlights
            let channel = CIVector(x: 0, y: 1, z: lift, w: -lift)
            image = image.applyingFilter("CIColorClamp").applyingFilter("CIColorPolynomial", parameters: [
                "inputRedCoefficients": channel, "inputGreenCoefficients": channel, "inputBlueCoefficients": channel
            ])
        }
        if brightness != 0 || contrast != 1 || saturation != 1 || blackPoint != 0 {
            image = image.applyingFilter("CILinearToSRGBToneCurve")
                .applyingFilter("CIColorControls", parameters: [
                    kCIInputBrightnessKey: brightness, kCIInputContrastKey: contrast, kCIInputSaturationKey: saturation
                ])
            if blackPoint != 0 {
                // Move the black endpoint while preserving white.
                let shift = 0.22 * blackPoint
                let channel = CIVector(x: -shift, y: 1 + shift, z: 0, w: 0)
                image = image.applyingFilter("CIColorPolynomial", parameters: [
                    "inputRedCoefficients": channel, "inputGreenCoefficients": channel, "inputBlueCoefficients": channel
                ])
            }
            image = image.applyingFilter("CISRGBToneCurveToLinear")
        }
        if warmth != 0 || tint != 0 {
            image = image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500 + 3000 * warmth, y: tint * 100),
                "inputTargetNeutral": CIVector(x: 6500, y: 0)])
        }
        if vibrance != 0 { image = image.applyingFilter("CIVibrance", parameters: ["inputAmount": vibrance]) }
        if smooth > 0 {
            image = image.applyingFilter("CINoiseReduction", parameters: [
                "inputNoiseLevel": 0.12 * smooth, "inputSharpness": 0.05])
        }
        if sharpness > 0 {
            image = image.applyingFilter("CISharpenLuminance", parameters: ["inputSharpness": sharpness])
        }
        if definition > 0 {
            let radius = max(1, min(size.width, size.height) * 0.012)
            image = image.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: radius, kCIInputIntensityKey: definition * 0.85
            ]).cropped(to: input.extent)
        }
        if vignette != 0 {
            image = image.applyingFilter("CIVignette", parameters: [
                "inputIntensity": vignette * (vignette > 0 ? 1.5 : 0.6), "inputRadius": 1])
        }
        image = look.apply(to: image.cropped(to: input.extent), response: styleResponse)
        guard !marks.isEmpty else { return image }
        return EditorMark.composite(marks, on: image, size: size)
    }

    func render(_ input: CIImage, outputSize: CGSize? = nil) -> CIImage {
        let image = straighten(input)
        let rect = cropRect(image.extent)
        let size = outputSize ?? CGSize(width: max(1, rect.width.rounded()), height: max(1, rect.height.rounded()))
        let transform = CGAffineTransform(scaleX: size.width / rect.width, y: size.height / rect.height)
            .translatedBy(x: -rect.minX, y: -rect.minY)
        let cropped = image.clampedToExtent().transformed(by: transform)
            .cropped(to: CGRect(origin: .zero, size: size))
        return finish(cropped)
    }

    private var withoutCaptions: Self {
        var value = self
        if !marks.contains(where: { $0.tool == .mosaic }) { value.marks = [] }
        return value
    }

    func composition(for asset: AVAsset, outputSize: CGSize? = nil) -> AVVideoComposition {
        // Video captions don't change over time. Rasterize them once per render size.
        let captions = CaptionLayer()
        let base = withoutCaptions
        let composition = AVMutableVideoComposition(asset: asset, applyingCIFiltersWithHandler: { request in
            let size = request.renderSize
            var result = base.render(request.sourceImage, outputSize: size)
            if !marks.isEmpty && base.marks.isEmpty {
                result = captions.image(marks, size: size).composited(over: result)
            }
            request.finish(with: result, context: nil)
        })
        composition.renderSize = outputSize ?? videoSize(composition.renderSize)
        return composition
    }

    static let musicTrack: CMPersistentTrackID = 7801
    func audioMix(for tracks: [AVAssetTrack]) -> AVAudioMix {
        let mix = AVMutableAudioMix()
        mix.inputParameters = tracks.map {
            let parameters = AVMutableAudioMixInputParameters(track: $0)
            parameters.setVolume(Float($0.trackID == Self.musicTrack ? musicVolume : volume), at: .zero)
            return parameters
        }
        return mix
    }

    func exportMovie(_ asset: AVAsset, duration: Double, to url: URL, outputSize: CGSize? = nil) async throws {
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw EditError("无法导出此视频。")
        }
        export.videoComposition = composition(for: asset, outputSize: outputSize)
        let end = self.end ?? duration
        guard end > start, end <= duration else { throw EditError("请重新选择视频片段。") }
        export.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       end: CMTime(seconds: end, preferredTimescale: 600))
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        if !tracks.isEmpty { export.audioMix = audioMix(for: tracks) }
        if #available(iOS 18, *) {
            try await export.export(to: url, as: .mov)
        } else {
            export.outputURL = url
            export.outputFileType = .mov
            await export.export()
            guard export.status == .completed else { throw export.error ?? EditError("视频导出未完成。") }
        }
    }
}


private final class CaptionLayer: @unchecked Sendable {
    private let lock = NSLock()
    private var cached: CIImage?
    func image(_ marks: [EditorMark], size: CGSize) -> CIImage {
        lock.lock()
        defer { lock.unlock() }
        if let cached, cached.extent.size == size { return cached }
        let clear = CIImage.clear.cropped(to: CGRect(origin: .zero, size: size))
        let image = EditorMark.composite(marks, on: clear, size: size)
        cached = image
        return image
    }
}

extension EditorMark {
    static let inks: [CGColor] = [
        CGColor(red: 0.98, green: 0.18, blue: 0.2, alpha: 1), CGColor(gray: 1, alpha: 1),
        CGColor(gray: 0, alpha: 1), CGColor(red: 1, green: 0.75, blue: 0, alpha: 1),
        CGColor(red: 0.05, green: 0.55, blue: 1, alpha: 1), CGColor(red: 0.1, green: 0.76, blue: 0.39, alpha: 1)
    ]

    // Marks are stored in normalized display coordinates, independent of preview resolution.
    static func composite(_ marks: [EditorMark], on image: CIImage, size: CGSize) -> CIImage {
        let short = min(size.width, size.height)
        var result = image
        for mask in [true, false] {
            let strokes = marks.filter { ($0.tool == .mosaic) == mask }
            guard !strokes.isEmpty else { continue }
            let scale = min(1, 4096 / max(size.width, size.height))
            guard let c = CGContext(data: nil, width: Int(ceil(size.width * scale)), height: Int(ceil(size.height * scale)),
                                    bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            c.scaleBy(x: scale, y: scale)
            c.setLineCap(.round)
            c.setLineJoin(.round)
            for stroke in strokes {
                let points = stroke.points.map { CGPoint(x: $0.x * size.width, y: (1 - $0.y) * size.height) }
                guard let first = points.first, let last = points.last else { continue }
                let ink = mask ? CGColor(gray: 1, alpha: 1) : inks[stroke.color]
                let width = max(1, short * stroke.width)
                c.setStrokeColor(ink)
                c.setLineWidth(width)
                switch stroke.tool {
                case .box:
                    c.stroke(CGRect(x: first.x, y: first.y, width: last.x - first.x, height: last.y - first.y).standardized)
                case .text, .sticker:
                    let font = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, width, nil)
                    let text = NSAttributedString(string: stroke.text, attributes: [
                        NSAttributedString.Key(kCTFontAttributeName as String): font,
                        NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink])
                    let line = CTLineCreateWithAttributedString(text)
                    let length = CTLineGetTypographicBounds(line, nil, nil, nil)
                    let factor = min(1, size.width * 0.94 / max(1, length))
                    c.saveGState()
                    c.translateBy(x: max(0, min(size.width - length * factor, first.x - length * factor / 2)),
                                  y: max(width * 0.2, min(size.height - width, first.y - width * 0.35)))
                    c.scaleBy(x: factor, y: factor)
                    c.setShadow(offset: .zero, blur: width * 0.1, color: CGColor(gray: 0, alpha: 0.6))
                    c.textPosition = .zero
                    CTLineDraw(line, c)
                    c.restoreGState()
                default:
                    c.beginPath()
                    c.move(to: first)
                    for point in points { c.addLine(to: point) }
                    c.strokePath()
                }
            }
            guard let bitmap = c.makeImage() else { continue }
            let overlay = CIImage(cgImage: bitmap).transformed(by: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
            if mask {
                let pixels = image.clampedToExtent().applyingFilter("CIPixellate", parameters: ["inputScale": max(5, short / 34)])
                result = pixels.applyingFilter("CIBlendWithAlphaMask", parameters: [
                    kCIInputMaskImageKey: overlay, kCIInputBackgroundImageKey: result])
            } else { result = overlay.composited(over: result) }
        }
        return result.cropped(to: image.extent)
    }
}

#if os(iOS)
private final class PairedClip {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
    deinit { try? FileManager.default.removeItem(at: url) }

    func load(_ live: PHLivePhoto) async throws {
        let resources = PHAssetResource.assetResources(for: live)
        guard let resource = resources.first(where: { $0.type == .fullSizePairedVideo })
                ?? resources.first(where: { $0.type == .pairedVideo }) else {
            throw EditError("无法读取实况视频。")
        }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try await PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options)
    }
}

final class EditSource {
    static let context = CIContext(options: [.cacheIntermediates: false])
    let input: PHContentEditingInput
    let movie: AVAsset?
    let duration: Double
    let hasSound: Bool
    let photoTime: Double
    let still: CIImage?
    private let clip: PairedClip?

    init(photo: Photo) async throws {
        guard photo.asset.canPerform(.content) else { throw EditError("系统未允许编辑这项内容。") }
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = true
        options.canHandleAdjustmentData = { _ in false }
        let source: PHContentEditingInput = try await withCheckedThrowingContinuation { continuation in
            photo.asset.requestContentEditingInput(with: options) { result, info in
                if let result { continuation.resume(returning: result) }
                else { continuation.resume(throwing: info[PHContentEditingInputErrorKey] as? Error
                    ?? EditError("无法读取原件，请检查网络及图库权限。")) }
            }
        }
        try Task.checkCancellation()
        input = source
        if photo.live {
            guard let live = source.livePhoto, let context = PHLivePhotoEditingContext(livePhotoEditingInput: source)
            else { throw EditError("无法读取完整实况，已停止编辑以保留动态内容。") }
            let pair = PairedClip()
            try await pair.load(live)
            clip = pair
            movie = AVURLAsset(url: pair.url)
            photoTime = context.photoTime.seconds
            still = context.fullSizeImage.oriented(context.orientation)
        } else if photo.video {
            guard let av = source.audiovisualAsset else { throw EditError("视频不可用。") }
            movie = av
            still = nil
            photoTime = 0
            clip = nil
        } else {
            guard let url = source.fullSizeImageURL, let image = CIImage(contentsOf: url) else {
                throw EditError("照片格式不支持编辑。")
            }
            still = image.oriented(forExifOrientation: source.fullSizeImageOrientation)
            movie = nil
            photoTime = 0
            clip = nil
        }
        if let movie {
            let length = try await movie.load(.duration).seconds
            guard length.isFinite, length > 0 else { throw EditError("无法读取视频时长。") }
            duration = length
            hasSound = try await !movie.loadTracks(withMediaType: .audio).isEmpty
        } else {
            duration = 0
            hasSound = false
        }
    }

    func frame(at seconds: Double?, small: Bool) async throws -> CIImage {
        if let seconds, let movie {
            let generator = AVAssetImageGenerator(asset: movie)
            generator.appliesPreferredTrackTransform = true
            if small { generator.maximumSize = CGSize(width: 1280, height: 1280) }
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.02, preferredTimescale: 600)
            let time = min(max(0, seconds), max(0, duration - 1.0 / 30))
            let sample = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600))
            return CIImage(cgImage: sample.image)
        }
        guard let still else { throw EditError("无法读取预览。") }
        let scale = min(1, 1280 / max(still.extent.width, still.extent.height))
        let smallImage = still.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = Self.context.createCGImage(smallImage, from: smallImage.extent) else {
            throw EditError("无法生成预览。")
        }
        return CIImage(cgImage: cg)
    }

    func save(_ edit: MediaAdjustments, photo: Photo, project: MovieProject?, asVideo: Bool) async throws {
        if asVideo, let project {
            let copy = EditorFile()
            try await edit.exportMovie(project.asset, duration: project.duration, to: copy.url)
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: copy.url, options: nil)
            }
            return
        }
        let output = PHContentEditingOutput(contentEditingInput: input)
        output.adjustmentData = PHAdjustmentData(formatIdentifier: "app.shiguang.mediaedit",
                                                  formatVersion: "4", data: try JSONEncoder().encode(edit))
        if photo.live {
            try await saveLive(edit, output)
        } else if let project {
            try await edit.exportMovie(project.asset, duration: project.duration, to: output.renderedContentURL)
        } else if let still {
            let color = CGColorSpace(name: CGColorSpace.sRGB)!
            try Self.context.writeJPEGRepresentation(of: edit.render(still), to: output.renderedContentURL,
                                                     colorSpace: color, options: [:])
        } else { throw EditError("找不到可编辑的原件。") }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [photo.id], options: nil)
        guard let fresh = assets.firstObject, fresh.canPerform(.content),
              fresh.modificationDate == photo.asset.modificationDate else {
            throw EditError("原件已变化或不可用，请退出编辑后重新打开。")
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: fresh).contentEditingOutput = output
        }
    }

    private func saveLive(_ edit: MediaAdjustments, _ output: PHContentEditingOutput) async throws {
        guard let context = PHLivePhotoEditingContext(livePhotoEditingInput: input) else {
            throw EditError("无法保存实况。")
        }
        let cover = edit.coverTime == nil ? nil : try await frame(at: edit.coverTime, small: false)
        let orientation = context.orientation
        let inverse: CGImagePropertyOrientation = orientation == .left ? .right : orientation == .right ? .left : orientation
        context.audioVolume = Float(edit.volume)
        context.frameProcessor = { frame, _ in
            let upright = frame.image.oriented(orientation)
            var source = upright
            if frame.type == .photo, let cover {
                var fit = MediaAdjustments()
                fit.ratio = upright.extent.width / upright.extent.height
                source = fit.render(cover, outputSize: upright.extent.size)
            }
            // PhotoKit retains its original still timestamp and paired frame dimensions.
            return edit.render(source, outputSize: upright.extent.size).oriented(inverse)
        }
        try await context.saveLivePhoto(to: output, options: nil)
    }
}
#endif
