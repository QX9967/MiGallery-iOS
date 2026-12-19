@preconcurrency import AVFoundation
import CoreImage
#if os(iOS)
import CoreTransferable
import UniformTypeIdentifiers
#endif

// Only files created by the editor are owned here. Undo retains their lifetime.
final class EditorFile: @unchecked Sendable {
    let url: URL
    init(ext: String = "mov") {
        url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }
    convenience init(copying source: URL) throws {
        self.init(ext: source.pathExtension)
        try FileManager.default.copyItem(at: source, to: url)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}

#if os(iOS)
extension EditorFile: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { file in try EditorFile(copying: file.file) }
    }
}
#endif

final class MovieProject: Equatable {
    static func == (lhs: MovieProject, rhs: MovieProject) -> Bool { lhs === rhs }
    let asset: AVAsset
    let duration: Double
    let hasSound: Bool
    let music: EditorFile?
    private let clips: [EditorFile]

    init(asset: AVAsset, duration: Double, hasSound: Bool, clips: [EditorFile] = [], music: EditorFile? = nil) {
        self.asset = asset
        self.duration = duration
        self.hasSound = hasSound
        self.clips = clips
        self.music = music
    }

    func changing(original: AVAsset, append: EditorFile? = nil, music: EditorFile?) async throws -> MovieProject {
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: 1) else {
            throw EditError("无法创建视频轨道。")
        }
        var files = clips
        if let append {
            // Normalize orientation and dimensions once when joining different cameras.
            let size = AVMutableVideoComposition(propertiesOf: original).renderSize
            let target = MediaAdjustments().videoSize(size)
            for item in (files.isEmpty ? [original] : []) + [AVURLAsset(url: append.url)] {
                let file = EditorFile()
                var fit = MediaAdjustments()
                fit.ratio = target.width / target.height
                let duration = try await item.load(.duration).seconds
                guard duration.isFinite, duration > 0, try await !item.loadTracks(withMediaType: .video).isEmpty
                else { throw EditError("无法读取选择的视频。") }
                try await fit.exportMovie(item, duration: duration, to: file.url, outputSize: target)
                files.append(file)
            }
        }
        let assets: [AVAsset] = files.isEmpty ? [original] : files.map { AVURLAsset(url: $0.url) }
        var sound: AVMutableCompositionTrack?
        var cursor = CMTime.zero
        for item in assets {
            guard let track = try await item.loadTracks(withMediaType: .video).first else { throw EditError("视频轨道不可用。") }
            let range = try await track.load(.timeRange)
            try video.insertTimeRange(range, of: track, at: cursor)
            if files.isEmpty { video.preferredTransform = try await track.load(.preferredTransform) }
            if let audio = try await item.loadTracks(withMediaType: .audio).first {
                if sound == nil { sound = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: 2) }
                let part = CMTimeRangeGetIntersection(range, otherRange: try await audio.load(.timeRange))
                if part.duration > .zero { try sound?.insertTimeRange(part, of: audio, at: cursor + part.start - range.start) }
            }
            cursor = cursor + range.duration
        }
        if let music {
            let audio = AVURLAsset(url: music.url)
            guard let track = try await audio.loadTracks(withMediaType: .audio).first,
                  let bus = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: MediaAdjustments.musicTrack)
            else { throw EditError("音频不可用，请选择本地音乐文件。") }
            let range = try await track.load(.timeRange)
            guard range.duration.seconds.isFinite, range.duration.seconds > 0.05 else { throw EditError("音频过短。") }
            var offset = CMTime.zero
            while offset < cursor {
                try Task.checkCancellation()
                let segment = CMTimeRange(start: range.start, duration: min(range.duration, cursor - offset))
                try bus.insertTimeRange(segment, of: track, at: offset)
                offset = offset + segment.duration
            }
        }
        return MovieProject(asset: composition, duration: cursor.seconds, hasSound: sound != nil, clips: files, music: music)
    }

    func frame(at position: Double, side: CGFloat = 1280) async throws -> CIImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: side, height: side)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.02, preferredTimescale: 600)
        let seconds = min(max(0, position), max(0, duration - 1.0 / 30))
        return CIImage(cgImage: try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image)
    }
}
