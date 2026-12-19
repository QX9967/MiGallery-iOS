import Foundation
@preconcurrency import Photos
import Vision

struct SceneResults {
    var matches = Set<String>()
    var scanned = 0
    var total = 0
    var skipped = 0
    var running: Bool { scanned < total }
}

// One local thumbnail at a time. Cancellation leaves completed entries available for the next query.
actor ImageSearch {
    static let shared = ImageSearch()
    private struct Entry: Codable {
        let modified: Date?
        let tags: [String]
    }
    private let file = URL.cachesDirectory.appending(path: "scene-tags-v1.json")
    private var cache: [String: Entry] = [:]
    private var dirty = false

    init() {
        cache = (try? JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: file))) ?? [:]
    }

    func run(_ photos: [Photo], labels: Set<String>,
             progress: @MainActor (SceneResults) -> Void) async {
        let candidates = photos.filter { !$0.video }
        let allowed = Set(candidates.map(\.id))
        let previous = cache.count
        cache = cache.filter { allowed.contains($0.key) }
        if previous != cache.count { dirty = true }
        defer { save() }
        var result = SceneResults(total: candidates.count)
        var pending: [Photo] = []
        for photo in candidates {
            if let entry = cache[photo.id], entry.modified == photo.asset.modificationDate {
                if !labels.isDisjoint(with: entry.tags) { result.matches.insert(photo.id) }
                result.scanned += 1
            } else { pending.append(photo) }
        }
        await progress(result)
        var last = Date()
        for photo in pending {
            guard !Task.isCancelled else { return }
            if let tags = autoreleasepool(invoking: { classify(photo.asset) }) {
                cache[photo.id] = Entry(modified: photo.asset.modificationDate, tags: tags)
                dirty = true
                if !labels.isDisjoint(with: tags) { result.matches.insert(photo.id) }
            } else { result.skipped += 1 }
            result.scanned += 1
            if !result.running || Date().timeIntervalSince(last) > 0.45 {
                await progress(result)
                last = Date()
            }
            if result.scanned.isMultiple(of: 500) { save() }
        }
    }

    func clearCache() throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        cache.removeAll()
        dirty = false
    }

    private func save() {
        guard dirty else { return }
        do {
            try JSONEncoder().encode(cache).write(to: file, options: .atomic)
            dirty = false
        } catch { /* A missing cache can be rebuilt from local thumbnails. */ }
    }

    private func classify(_ asset: PHAsset) -> [String]? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.isNetworkAccessAllowed = false
        options.resizeMode = .fast
        options.deliveryMode = .highQualityFormat
        var tags: [String]?
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 384, height: 384),
                                              contentMode: .aspectFit, options: options) { image, _ in
            #if os(iOS)
            guard let cg = image?.cgImage else { return }
            #else
            guard let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            #endif
            let request = VNClassifyImageRequest()
            let handler = VNImageRequestHandler(cgImage: cg)
            do {
                try handler.perform([request])
                tags = SceneWords.acceptedTags((request.results ?? []).map { ($0.identifier, $0.confidence) })
            } catch { return }
        }
        return tags
    }
}
