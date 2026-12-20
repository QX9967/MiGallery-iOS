@preconcurrency import AVFoundation
@preconcurrency import Photos
import CoreImage
import ImageIO
import CoreText
import UniformTypeIdentifiers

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

    static func analyze(_ image: CIImage, baseline: MediaAdjustments) -> AutomaticCorrection? {
        guard let stats = StyleStatistics.analyze(image, context: analysisContext) else { return nil }
        // Measure the public Core Image suggestions on a reference frame only.
        // Their tone curve has no one-to-one correspondence with Photos sliders.
        let filters = image.autoAdjustmentFilters(options: [
            .enhance: true, .redEye: false, .crop: false, .level: false, .features: []
        ])
        var suggested = image
        for filter in filters where ["CIVibrance", "CIExposureAdjust", "CIHighlightShadowAdjust",
                                     "CIToneCurve", "CIColorControls"].contains(filter.name) {
            filter.setValue(suggested, forKey: kCIInputImageKey)
            if let output = filter.outputImage { suggested = output.cropped(to: image.extent) }
        }
        let spread = stats.p98 - stats.p02
        var guide = stats
        if spread > 0.08, let result = StyleStatistics.analyze(suggested, context: analysisContext),
           abs(result.p50 - stats.p50) < 0.18,
           abs(result.p50 - 0.5) <= abs(stats.p50 - 0.5) + 0.02 {
            guide = result
        }

        // Limit midpoint correction on backlit scenes. Lift shadows separately
        // and reserve headroom when the upper tail is already near white.
        func unit(_ x: Double) -> Double { min(1, max(0, x)) }
        let middle = 0.6 * stats.p50 + 0.2 * (1 + stats.tonalRange - stats.highKey)
        let bias = (0.5 - middle) * 0.65 + (guide.p50 - stats.p50) * 0.55
        let bright = unit((stats.p98 - 0.77) / 0.23)
        let dark = unit((0.24 - stats.p10) / 0.24)
        let flat = unit((0.80 - spread) / 0.60)
        let detail = unit(spread / 0.25)
        let lift = bias > 0 ? bias * (1 - 0.8 * bright) : bias * (1 - 0.5 * dark)
        let color = unit(1 - stats.meanChroma / 0.36)
        var changes: [Change] = []
        func add(_ channel: Channel, _ delta: Double, _ range: ClosedRange<Double> = -1...1) {
            let start = baseline[keyPath: channel.key]
            let target = min(range.upperBound, max(range.lowerBound, start + delta))
            if abs(target - start) > 0.0001 {
                changes.append(Change(channel: channel, start: start, target: target))
            }
        }
        add(.exposure, 1.55 * lift, -2...2)
        add(.brightness, 0.17 * lift, -0.5...0.5)
        add(.brilliance, detail * (0.08 + 0.15 * dark + 0.12 * flat + 0.3 * bias))
        add(.highlights, min(0, (guide.p98 - stats.p98) - 0.32 * bright))
        add(.shadows, detail * max(0, 0.18 * dark + 0.5 * (guide.p10 - stats.p10)))
        add(.contrast, detail * (0.10 * flat - 0.025 * bright * dark), 0.5...1.5)
        add(.blackPoint, detail * min(0.16, max(0, stats.p02 - 0.025) * 0.65))
        add(.vibrance, detail * color * (0.09 + min(0.12, max(0, guide.meanChroma - stats.meanChroma))))
        return changes.isEmpty ? nil : AutomaticCorrection(changes: changes)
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
        var image = input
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

    // Encode the upright, flattened pixels so source orientation and
    // auxiliary data cannot conflict with the new crop in PhotoKit.
    func writeJPEG(_ input: CIImage, to destination: URL, context: CIContext) throws {
        let color = CGColorSpace(name: CGColorSpace.sRGB)!
        let rendered = render(input)
        guard let pixels = context.createCGImage(rendered, from: rendered.extent,
                                                      format: .RGBA8, colorSpace: color),
              let writer = CGImageDestinationCreateWithURL(destination as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw EditError("无法生成裁切后的照片。") }
        CGImageDestinationAddImage(writer, pixels, [kCGImageDestinationLossyCompressionQuality: 0.96,
                                                   kCGImagePropertyOrientation: 1] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw EditError("无法写入照片。") }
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

// PhotoKit only supplies the unrendered base when we can replay the entire
// recipe. Movie projects can include external clips and audio not in this data.
extension MediaAdjustments {
    private static let adjustmentID = "app.shiguang.mediaedit"
    private static let adjustmentVersion = "5"

    func adjustmentData() throws -> PHAdjustmentData {
        PHAdjustmentData(formatIdentifier: Self.adjustmentID, formatVersion: Self.adjustmentVersion,
                         data: try JSONEncoder().encode(self))
    }

    static func savedPhotoEdit(_ record: PHAdjustmentData) -> Self? {
        guard record.formatIdentifier == adjustmentID, record.formatVersion == adjustmentVersion,
              let edit = try? JSONDecoder().decode(Self.self, from: record.data),
              (0...3).contains(edit.turns), (1...4).contains(edit.zoom),
              edit.ratio == 0 || (0.001...1000).contains(edit.ratio),
              (0...1).contains(edit.horizontal), (0...1).contains(edit.vertical),
              edit.start == 0, edit.end == nil,
              edit.marks.allSatisfy({ EditorMark.inks.indices.contains($0.color) }) else { return nil }
        return edit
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
    let savedEdit: MediaAdjustments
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
        let isPhoto = !photo.video
        options.canHandleAdjustmentData = { isPhoto && MediaAdjustments.savedPhotoEdit($0) != nil }
        let source: PHContentEditingInput = try await withCheckedThrowingContinuation { continuation in
            photo.asset.requestContentEditingInput(with: options) { result, info in
                if let result { continuation.resume(returning: result) }
                else { continuation.resume(throwing: info[PHContentEditingInputErrorKey] as? Error
                    ?? EditError("无法读取原件，请检查网络及图库权限。")) }
            }
        }
        try Task.checkCancellation()
        input = source
        savedEdit = isPhoto ? source.adjustmentData.flatMap(MediaAdjustments.savedPhotoEdit) ?? MediaAdjustments() : MediaAdjustments()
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
        output.adjustmentData = try edit.adjustmentData()
        if photo.live {
            try await saveLive(edit, output)
        } else if let project {
            try await edit.exportMovie(project.asset, duration: project.duration, to: output.renderedContentURL)
        } else if let still {
            // The default PhotoKit output may be HEIC even when the renderer
            // encodes JPEG. Ask for the URL matching the actual bitstream.
            let destination = try output.renderedContentURL(for: .jpeg)
            try edit.writeJPEG(still, to: destination, context: Self.context)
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
            // Apply the same normalized selection to the still and the paired
            // video. Stretching the crop back to the source aspect distorts it.
            let size = edit.videoSize(source.extent.size)
            return edit.render(source, outputSize: size).oriented(inverse)
        }
        try await context.saveLivePhoto(to: output, options: nil)
    }
}
#endif
