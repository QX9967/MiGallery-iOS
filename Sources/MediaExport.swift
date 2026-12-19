@preconcurrency import AVFoundation
@preconcurrency import Photos
import CoreImage
import ImageIO

struct EditError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

extension MediaAdjustments {
    func render(_ image: CIImage, outputSize: CGSize? = nil) -> CIImage {
        let rect = cropRect(image.extent)
        let size = outputSize ?? CGSize(width: max(1, rect.width.rounded()), height: max(1, rect.height.rounded()))
        let transform = CGAffineTransform(scaleX: size.width / rect.width, y: size.height / rect.height)
            .translatedBy(x: -rect.minX, y: -rect.minY)
        var cropped = image.clampedToExtent().transformed(by: transform)
            .cropped(to: CGRect(origin: .zero, size: size))
        if style != .original && strength > 0 {
            let (r, g, b) = style.rgb
            func gain(_ value: Double) -> CGFloat { 1 + strength * (value - 1) }
            cropped = cropped.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: gain(r), y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: gain(g), z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: gain(b), w: 0)
            ])
        }
        if brightness == 0 && contrast == 1 && saturation == 1 { return cropped }
        return cropped.applyingFilter("CIColorControls", parameters: [
            kCIInputBrightnessKey: brightness, kCIInputContrastKey: contrast, kCIInputSaturationKey: saturation
        ])
    }

    func composition(for asset: AVAsset) -> AVVideoComposition {
        let composition = AVMutableVideoComposition(asset: asset, applyingCIFiltersWithHandler: { request in
            let result = render(request.sourceImage, outputSize: request.renderSize)
            request.finish(with: result, context: nil)
        })
        let crop = cropRect(CGRect(origin: .zero, size: composition.renderSize))
        composition.renderSize = CGSize(width: max(2, floor(crop.width / 2) * 2),
                                        height: max(2, floor(crop.height / 2) * 2))
        return composition
    }

    func exportMovie(_ asset: AVAsset, duration: Double, to url: URL) async throws {
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw EditError("无法导出此视频。")
        }
        export.videoComposition = composition(for: asset)
        let end = self.end ?? duration
        guard end > start, end <= duration else { throw EditError("请重新选择视频片段。") }
        export.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       end: CMTime(seconds: end, preferredTimescale: 600))
        if volume != 1 {
            let mix = AVMutableAudioMix()
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            mix.inputParameters = tracks.map {
                let parameters = AVMutableAudioMixInputParameters(track: $0)
                parameters.setVolume(Float(volume), at: .zero)
                return parameters
            }
            export.audioMix = mix
        }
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

    func save(_ edit: MediaAdjustments, photo: Photo) async throws {
        let output = PHContentEditingOutput(contentEditingInput: input)
        output.adjustmentData = PHAdjustmentData(formatIdentifier: "app.shiguang.mediaedit",
                                                  formatVersion: "1", data: try JSONEncoder().encode(edit))
        if photo.live {
            try await saveLive(edit, output)
        } else if let movie {
            try await edit.exportMovie(movie, duration: duration, to: output.renderedContentURL)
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
