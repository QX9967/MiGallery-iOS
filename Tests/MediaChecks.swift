import AVFoundation
import CoreImage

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

    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appendingPathComponent("original.mov")
        let output = folder.appendingPathComponent("edited.mov")
        var edit = MediaAdjustments()
        edit.ratio = 1
        edit.horizontal = 1
        let gray = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: bounds)
        var samples = Set<[UInt8]>()
        for style in ToneStyle.allCases {
            var look = MediaAdjustments()
            look.style = style
            samples.insert(pixel(look.render(gray), 20))
            look.strength = 0
            precondition(pixel(look.render(gray), 20) == pixel(gray, 20))
        }
        precondition(samples.count == ToneStyle.allCases.count)
        print("PASS — distinct tone styles and zero intensity")
        let cropped = edit.render(sample)
        precondition(cropped.extent.size == CGSize(width: 180, height: 180))
        precondition(pixel(cropped, 5)[0] > 220 && pixel(cropped, 35)[2] > 220)
        edit.brightness = 0.2
        edit.contrast = 0.8
        edit.saturation = 0
        let still = folder.appendingPathComponent("edited.jpg")
        try context.writeJPEGRepresentation(of: edit.render(sample), to: still, colorSpace: rgb)
        let result = pixel(CIImage(contentsOf: still)!, 55)
        precondition(abs(Int(result[0]) - Int(result[2])) < 5 && result[1] > 50)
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
        let level = try await peak(video)
        edit.volume = 0
        let muted = folder.appendingPathComponent("muted.mov")
        try await edit.exportMovie(clip, duration: 1, to: muted)
        let silent = try await peak(AVURLAsset(url: muted))
        print("Half volume and muted peaks", level, silent)
        guard (6000...11500).contains(level), silent < 40 else { throw EditError("Unexpected audio levels") }
        print("PASS — volume and mute")
    }
}
