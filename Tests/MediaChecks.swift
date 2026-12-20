import AVFoundation
import CoreImage
import ImageIO
import Photos

// Runs on macOS with synthetic frames and temporary files only.
@main
struct MediaChecks {
    static let context = CIContext(options: [.cacheIntermediates: false])
    static let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    static let bounds = CGRect(x: 0, y: 0, width: 320, height: 180)
    static var sample: CIImage {
        let red = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 180))
        return red.composited(over: CIImage(color: .blue).cropped(to: bounds))
    }

    static func pixel(_ image: CIImage, _ x: Int) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &data, rowBytes: 4, bounds: CGRect(x: x, y: 30, width: 1, height: 1),
                       format: .RGBA8, colorSpace: rgb)
        return data
    }

    static func makeMovie(_ url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180
        ])
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? EditError("Cannot start writer") }
        writer.startSession(atSourceTime: .zero)
        for i in 0..<30 {
            while !input.isReadyForMoreMediaData {
                if let error = writer.error { throw error }
                try await Task.sleep(for: .milliseconds(5))
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adapter.pixelBufferPool!, &buffer)
            context.render(sample, to: buffer!, bounds: bounds, colorSpace: rgb)
            guard adapter.append(buffer!, withPresentationTime: CMTime(value: Int64(i), timescale: 30)) else {
                throw writer.error ?? EditError("Cannot append frame")
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw error }
    }

    static func makeTone(_ url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100)!
        buffer.frameLength = 44100
        for i in 0..<44100 {
            buffer.floatChannelData![0][i] = Float(0.5 * sin(Double(i) * 440 * 2 * .pi / 44100))
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    static func peak(_ asset: AVAsset) async throws -> Int {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return 0 }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? EditError("Audio read failed") }
        var maxLevel = 0
        while let sample = output.copyNextSampleBuffer(), let bytes = CMSampleBufferGetDataBuffer(sample) {
            let length = CMBlockBufferGetDataLength(bytes)
            var data = [Int16](repeating: 0, count: length / 2)
            guard CMBlockBufferCopyDataBytes(bytes, atOffset: 0, dataLength: length, destination: &data) == noErr
            else { throw EditError("Audio copy failed") }
            for value in data { maxLevel = max(maxLevel, abs(Int(value))) }
        }
        if let error = reader.error { throw error }
        return maxLevel
    }

    static func styleChecks() throws {
        precondition(StyleStatistics(rgba: [0, 0, 0, 0]) == nil)
        let gray = StyleStatistics(rgba: [128, 128, 128, 255, 0, 0, 0, 0])!
        precondition(gray.p50 == 0.501953125 && abs(gray.blackPoint - 0.229662782885148) < 1e-12)
        let ramp = (0...255).flatMap { i -> [UInt8] in [UInt8(i), UInt8(i), UInt8(i), 255] }
        let stats = StyleStatistics(rgba: ramp)!
        precondition(stats.p50 == 0.5 && stats.whitePoint == 1 && stats.response.contrast < 0.6)
        let red = StyleStatistics(rgba: [255, 0, 0, 255])!
        let neutral = StyleStatistics(rgba: [85, 85, 85, 255])!
        precondition(red.p50 == neutral.p50 && red.response == neutral.response)
        precondition(red.meanChroma == 1 && neutral.meanChroma == 0)
        let weighted = StyleStatistics(rgba: [0, 0, 0, 85, 192, 192, 192, 255])!
        precondition(weighted.p25 == 1.0 / 256 && weighted.p50 > 0.75)
        for level in [0.14, 0.87] {
            let image = CIImage(color: CIColor(red: level, green: level, blue: level)).cropped(to: bounds)
            let response = StyleStatistics.analyze(image, context: context)!.response
            var edit = MediaAdjustments()
            edit.look = PhotoLook(tone: level < 0.5 ? -100 : 100)
            let unprotected = pixel(edit.render(image), 20)[0]
            edit.styleResponse = response
            let saved = try JSONDecoder().decode(MediaAdjustments.self, from: JSONEncoder().encode(edit))
            let protected = pixel(saved.render(image), 20)[0]
            let original = pixel(image, 20)[0]
            if level < 0.5 { precondition(unprotected < protected && protected < original) }
            else { precondition(original < protected && protected < unprotected) }
            edit.look.intensity = 0
            precondition(pixel(edit.render(image), 20)[0] == original)
        }
        print("PASS — tone statistics, alpha weighting, highlight and shadow protection, response coding")
    }

    static func main() async throws {
        try styleChecks()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appendingPathComponent("original.mov")
        let output = folder.appendingPathComponent("edited.mov")
        var edit = MediaAdjustments()
        edit.ratio = 1
        edit.horizontal = 1
        let gray = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: bounds)
        precondition(PhotoLook.Preset.allCases.map(\.rawValue) == [
            "冷调玫瑰色", "中性", "玫瑰金色", "金色", "琥珀色", "标准", "鲜明", "自然",
            "耀目", "反差色", "安静", "温馨", "飘渺", "暗色黑白", "黑白对比"
        ])
        let patch = CIImage(color: CIColor(red: 0.58, green: 0.39, blue: 0.27)).cropped(to: bounds)
        var styled = MediaAdjustments()
        var previews = Set<[UInt8]>()
        for preset in PhotoLook.Preset.allCases {
            styled.look = PhotoLook(preset: preset)
            let rgb = pixel(styled.render(patch), 30)
            previews.insert(rgb)
            if preset.monochrome {
                precondition(abs(Int(rgb[0]) - Int(rgb[2])) <= 1)
                styled.look.color = 90
                precondition(pixel(styled.render(patch), 30) != rgb)
            }
            styled.look.intensity = 0
            precondition(pixel(styled.render(patch), 30) == pixel(patch, 30))
        }
        precondition(previews.count == PhotoLook.Preset.allCases.count)
        styled.look = PhotoLook(tone: -100)
        let dark = pixel(styled.render(gray), 20)
        styled.look.tone = 100
        let bright = pixel(styled.render(gray), 20)
        precondition(dark[0] < pixel(gray, 20)[0] && bright[0] > pixel(gray, 20)[0])
        styled.look = PhotoLook(color: -100)
        let mono = pixel(styled.render(patch), 20)
        precondition(abs(Int(mono[0]) - Int(mono[2])) <= 1)
        styled.look.color = 100
        let vivid = pixel(styled.render(patch), 20)
        precondition(vivid[0] > pixel(patch, 20)[0] && vivid[2] < pixel(patch, 20)[2])
        styled.look = PhotoLook(preset: .roseGold, tone: -30, color: 26, intensity: 65)
        styled.styleResponse = StyleStatistics(rgba: [0, 0, 0, 255, 255, 255, 255, 255])!.response
        styled.ratio = 1
        styled.brilliance = 0.4
        styled.blackPoint = 0.2
        styled.definition = 0.25
        styled.exposure = 0.2
        let preview = pixel(styled.render(patch, outputSize: CGSize(width: 90, height: 90)), 40)
        let jpeg = folder.appendingPathComponent("style.jpg")
        try styled.writeJPEG(patch, to: jpeg, context: context)
        let saved = CIImage(contentsOf: jpeg)!
        precondition(saved.extent.size == CGSize(width: 180, height: 180))
        let exported = pixel(saved, 80)
        precondition(zip(preview, exported).allSatisfy { abs(Int($0) - Int($1)) < 5 })
        print("PASS — style presets, axes, zero intensity, preview and JPEG", preview, exported)
        var tuning = MediaAdjustments()
        tuning.blackPoint = 0.8
        precondition(pixel(tuning.render(gray), 20)[0] < pixel(gray, 20)[0])
        tuning.blackPoint = -0.8
        precondition(pixel(tuning.render(gray), 20)[0] > pixel(gray, 20)[0])
        tuning = MediaAdjustments()
        tuning.brilliance = 0.8
        precondition(pixel(tuning.render(gray), 20)[0] > pixel(gray, 20)[0])
        tuning.brilliance = -0.8
        precondition(pixel(tuning.render(gray), 20)[0] < pixel(gray, 20)[0])
        let light = CIImage(color: CIColor(red: 0.84, green: 0.84, blue: 0.84)).cropped(to: bounds)
        tuning = MediaAdjustments()
        tuning.highlights = 1
        precondition(pixel(tuning.render(light), 20)[0] > pixel(light, 20)[0])
        tuning.highlights = -1
        precondition(pixel(tuning.render(light), 20)[0] < pixel(light, 20)[0])
        let edge = gray.cropped(to: CGRect(x: 0, y: 0, width: 160, height: 180)).composited(over: patch)
        tuning = MediaAdjustments()
        tuning.definition = 1
        precondition(pixel(tuning.render(edge), 159) != pixel(edge, 159))
        tuning = MediaAdjustments()
        tuning.exposure = -0.2
        let manual = pixel(tuning.render(patch), 20)
        for level in [0.20, 0.80] {
            let scene = CIImage(color: CIColor(red: level, green: level, blue: level)).cropped(to: bounds)
            var auto = MediaAdjustments()
            auto.setAutomatic(AutomaticCorrection.analyze(scene, baseline: auto))
            precondition(auto.exposure != 0 && auto.brightness != 0)
            precondition(level < 0.5 ? auto.exposure > 0 : auto.exposure < 0)
            let before = Int(pixel(scene, 20)[0])
            let after = Int(pixel(auto.render(scene), 20)[0])
            print("Auto gray", before, after)
            fflush(stdout)
            precondition(level < 0.5 ? after >= before + 5 : after <= before - 5)
        }
        let baseline = tuning
        tuning.setAutomatic(AutomaticCorrection.analyze(patch, baseline: baseline))
        precondition(tuning.automatic != nil && pixel(tuning.render(patch), 20) != manual)
        let snapshot = try JSONEncoder().encode(tuning)
        let decoded = try JSONDecoder().decode(MediaAdjustments.self, from: snapshot)
        precondition(tuning == decoded)
        let full = tuning
        tuning.autoIntensity = 0.5
        precondition(abs(tuning.exposure - (full.exposure + baseline.exposure) / 2) < 0.00001)
        precondition(tuning.brightness == full.brightness / 2)
        tuning.autoIntensity = 1
        precondition(tuning == full)
        var override = tuning
        override.setManual(\.exposure, value: 0.42)
        override.autoIntensity = 0.4
        precondition(override.exposure == 0.42)
        override.setAutomatic(nil)
        precondition(override.exposure == 0.42 && override.brightness == 0)
        tuning.autoIntensity = 0
        precondition(tuning.exposure == baseline.exposure && tuning.brightness == 0)
        tuning.setAutomatic(nil)
        precondition(tuning == baseline)
        precondition(pixel(tuning.render(patch), 20) == manual)
        print("PASS — black point, brilliance, definition and reversible Core Image auto enhancement")
        var prior = styled
        prior.setAutomatic(full.automatic)
        prior.setManual(\.exposure, value: 0.42)
        prior.zoom = 2
        prior.horizontal = 0.8
        prior.vertical = 0.7
        let record = try prior.adjustmentData()
        var resumed = MediaAdjustments.savedPhotoEdit(record)!
        precondition(resumed == prior && resumed.cropRect(bounds) == prior.cropRect(bounds))
        resumed.resizeCorner(in: bounds, left: true, top: true, dx: -0.3, dy: -0.3, initial: prior)
        precondition(resumed.cropRect(bounds).contains(prior.cropRect(bounds).insetBy(dx: 0.01, dy: 0.01)))
        precondition(resumed.render(sample).extent.width > prior.render(sample).extent.width)
        let expandedRecord = try resumed.adjustmentData()
        var reopened = MediaAdjustments.savedPhotoEdit(expandedRecord)!
        precondition(reopened == resumed)
        reopened.resetCrop()
        prior.resetCrop()
        precondition(reopened == prior && reopened.exposure == 0.42 && reopened.automatic != nil)
        precondition(pixel(reopened.render(sample), 20) == pixel(prior.render(sample), 20))
        for (identifier, version, data) in [("other.app", "5", record.data),
                                             (record.formatIdentifier, "99", record.data),
                                             (record.formatIdentifier, "5", Data("{}".utf8))] {
            let unsupported = PHAdjustmentData(formatIdentifier: identifier, formatVersion: version, data: data)
            precondition(MediaAdjustments.savedPhotoEdit(unsupported) == nil)
        }
        print("PASS — reopen saved crop, expand, resave, retain style and tuning, reject incompatible records")
        let cropped = edit.render(sample)
        precondition(cropped.extent.size == CGSize(width: 180, height: 180))
        precondition(pixel(cropped, 5)[0] > 220 && pixel(cropped, 35)[2] > 220)
        edit.brightness = 0.2
        edit.contrast = 0.8
        edit.saturation = 0
        let still = folder.appendingPathComponent("edited.jpg")
        try edit.writeJPEG(sample, to: still, context: context)
        let encoded = CGImageSourceCreateWithURL(still as CFURL, nil)!
        let properties = CGImageSourceCopyPropertiesAtIndex(encoded, 0, nil) as! [String: Any]
        precondition(CGImageSourceGetType(encoded) as String? == "public.jpeg")
        // ImageIO can omit the default upright orientation.
        precondition((properties[kCGImagePropertyOrientation as String] as? Int ?? 1) == 1)
        precondition(properties[kCGImagePropertyPixelWidth as String] as? Int == 180)
        precondition(properties[kCGImagePropertyPixelHeight as String] as? Int == 180)
        let result = pixel(CIImage(contentsOf: still)!, 55)
        precondition(abs(Int(result[0]) - Int(result[2])) < 5 && result[1] > 50)
        var portraitEdit = MediaAdjustments()
        portraitEdit.turns = 1
        let portrait = folder.appendingPathComponent("rotated.jpg")
        try portraitEdit.writeJPEG(sample, to: portrait, context: context)
        let upright = CIImage(contentsOf: portrait, options: [.applyOrientationProperty: true])!
        precondition(upright.extent.size == CGSize(width: 180, height: 320))
        precondition(pixel(upright, 50)[0] > 220 && pixel(upright, 50)[2] < 30)
        print("PASS — crop position, brightness, contrast, saturation and JPEG")
        try await makeMovie(input)
        edit.brightness = 0
        edit.contrast = 1
        edit.saturation = 1
        edit.start = 0.2
        edit.end = 0.8
        let tone = folder.appendingPathComponent("tone.caf")
        try makeTone(tone)
        let clip = AVMutableComposition()
        for url in [input, tone] {
            let asset = AVURLAsset(url: url)
            let track = try await asset.load(.tracks).first!
            let type = url == input ? AVMediaType.video : AVMediaType.audio
            let added = clip.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)!
            let range = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))
            try added.insertTimeRange(range, of: track, at: .zero)
        }
        edit.volume = 0.5
        try await edit.exportMovie(clip, duration: 1, to: output)
        let video = AVURLAsset(url: output)
        let duration = try await video.load(.duration).seconds
        let cg = try await AVAssetImageGenerator(asset: video).image(at: .zero).image
        let frame = CIImage(cgImage: cg)
        print("Exported movie", duration, frame.extent, pixel(frame,5), pixel(frame,35))
        guard abs(duration - 0.6) < 0.04, frame.extent == cropped.extent,
              pixel(frame,5)[0] > 185, pixel(frame,35)[2] > 185 else { throw EditError("Bad crop or time range") }
        print("PASS — MOV trim, dimensions and crop position")
        var monochrome = MediaAdjustments()
        monochrome.look = PhotoLook(preset: .contrastMono)
        monochrome.styleResponse = StyleStatistics.analyze(sample, context: context)?.response
        monochrome.brilliance = 0.4
        let monoURL = folder.appendingPathComponent("mono.mov")
        try await monochrome.exportMovie(clip, duration: 1, to: monoURL)
        let monoFrame = try await AVAssetImageGenerator(asset: AVURLAsset(url: monoURL)).image(at: .zero).image
        let channels = pixel(CIImage(cgImage: monoFrame), 50)
        precondition(abs(Int(channels[0]) - Int(channels[2])) < 6 && channels[0] > 10)
        print("PASS — monochrome style and brilliance in movie export")
        let level = try await peak(video)
        edit.volume = 0
        let muted = folder.appendingPathComponent("muted.mov")
        try await edit.exportMovie(clip, duration: 1, to: muted)
        let silent = try await peak(AVURLAsset(url: muted))
        print("Half volume and muted peaks", level, silent)
        guard (6000...11500).contains(level), silent < 40 else { throw EditError("Unexpected audio levels") }
        print("PASS — volume and mute")
        var adjusted = MediaAdjustments()
        adjusted.turns = 1
        precondition(adjusted.render(sample).extent.size == CGSize(width: 180, height: 320))
        adjusted.maxSide = 160
        precondition(adjusted.videoSize(bounds.size) == CGSize(width: 90, height: 160))
        let rotatedURL = folder.appendingPathComponent("rotated.mov")
        try await adjusted.exportMovie(clip, duration: 1, to: rotatedURL)
        let rotated = try await AVAssetImageGenerator(asset: AVURLAsset(url: rotatedURL)).image(at: .zero).image
        precondition(rotated.width == 90 && rotated.height == 160)
        adjusted = MediaAdjustments()
        adjusted.mirrored = true
        precondition(pixel(adjusted.render(sample), 25)[2] > 235)
        adjusted.keystoneX = 0.15
        adjusted.keystoneY = -0.1
        adjusted.rotation = 12
        adjusted.highlights = -0.35
        adjusted.shadows = 0.45
        adjusted.vibrance = 0.3
        adjusted.tint = 0.25
        adjusted.warmth = 0.5
        adjusted.sharpness = 0.5
        adjusted.smooth = 0.2
        adjusted.vignette = 0.2
        let tuned = adjusted.render(sample)
        precondition(tuned.extent == bounds && pixel(tuned, 60)[3] == 255)
        print("PASS — movie resolution, quarter turn, mirror, perspective and detail filters")

        let line = [CGPoint(x: 0.1, y: 5.0 / 6), CGPoint(x: 0.9, y: 5.0 / 6)]
        adjusted = MediaAdjustments()
        adjusted.marks = [EditorMark(tool: .pen, points: line, color: 1, width: 0.04)]
        precondition(pixel(adjusted.render(sample), 60)[1] > 220)
        adjusted.marks = [EditorMark(tool: .mosaic, points: line, width: 0.12)]
        let checker = CIFilter(name: "CICheckerboardGenerator", parameters: ["inputWidth": 2.0])!.outputImage!.cropped(to: bounds)
        let mosaic = adjusted.render(checker)
        precondition((150...170).contains { pixel(mosaic, $0) != pixel(checker, $0) })
        precondition(pixel(mosaic, 8) == pixel(checker, 8))
        adjusted.marks = [EditorMark(tool: .text, points: [CGPoint(x: 0.5, y: 5.0 / 6)], color: 1, width: 0.15, text: "测试")]
        let caption = adjusted.render(sample)
        precondition((125...195).contains { pixel(caption, $0)[1] > 125 })
        print("PASS — ink, mosaic and Chinese caption pixels")

        let project = MovieProject(asset: clip, duration: 1, hasSound: true)
        let second = try EditorFile(copying: input)
        let soundtrack = try EditorFile(copying: tone)
        let joined = try await project.changing(original: clip, append: second, music: soundtrack)
        guard abs(joined.duration - 2) < 0.08 else { throw EditError("Bad joined duration") }
        let mixURL = folder.appendingPathComponent("joined.mov")
        var mix = MediaAdjustments()
        mix.marks = [EditorMark(tool: .pen, points: line, color: 1, width: 0.05)]
        mix.volume = 0
        mix.musicVolume = 0.5
        try await mix.exportMovie(joined.asset, duration: joined.duration, to: mixURL)
        let mixed = AVURLAsset(url: mixURL)
        let captionedMovie = try await AVAssetImageGenerator(asset: mixed).image(at: .zero).image
        precondition(pixel(CIImage(cgImage: captionedMovie), 80)[1] > 180)
        let mixedPeak = try await peak(mixed)
        let joinedDuration = try await mixed.load(.duration).seconds
        guard (6000...11500).contains(mixedPeak), abs(joinedDuration - 2) < 0.08 else {
            throw EditError("Unexpected joined movie or soundtrack")
        }
        let removed = try await joined.changing(original: clip, music: nil)
        let originalTracks = try await removed.asset.loadTracks(withMediaType: .audio)
        precondition(removed.music == nil && originalTracks.count == 1)
        print("PASS — clip joining, repeated music, separate mute and removal")
    }
}
