import SwiftUI
@preconcurrency import Photos
#if os(iOS)
import UIKit
import AVKit
typealias PhotoImage = UIImage
#else
import AppKit
typealias PhotoImage = NSImage
#endif

#if os(iOS)
@MainActor
final class ThumbnailLoader {
    static let shared = ThumbnailLoader()
    private let manager = PHImageManager.default()
    private final class Entry {
        let image: UIImage
        let side: Int
        init(_ image: UIImage, side: Int) { self.image = image; self.side = side }
    }
    private let cache = NSCache<NSString, Entry>()
    private struct Job {
        let id: UUID
        let asset: PHAsset
        let key: NSString
        let side: Int
        let receive: (UIImage?) -> Void
    }
    private var pending = [Job]()
    private var upgrades = [Job]()
    private var active = [UUID: PHImageRequestID]()
    private var fastUntil = 0.0
    private var wakeup: Task<Void, Never>?

    private init() {
        cache.totalCostLimit = 64 * 1024 * 1024
        cache.countLimit = 900
    }

    func clear() {
        pending.removeAll()
        upgrades.removeAll()
        for request in active.values { manager.cancelImageRequest(request) }
        active.removeAll()
        cache.removeAllObjects()
    }

    // A single timer per fling. Scrolling never publishes state to the grid.
    func scrollingQuickly() {
        fastUntil = CACurrentMediaTime() + 0.12
        guard wakeup == nil else { return }
        wakeup = Task {
            while fastUntil > CACurrentMediaTime() {
                try? await Task.sleep(for: .seconds(max(0, fastUntil - CACurrentMediaTime())))
            }
            wakeup = nil
            pump()
        }
    }

    private func key(_ photo: Photo) -> NSString {
        "\(photo.id)-\(photo.asset.modificationDate?.timeIntervalSince1970 ?? 0)" as NSString
    }

    func cached(_ photo: Photo) -> UIImage? { cache.object(forKey: key(photo))?.image }

    func load(_ photo: Photo, side: Int, id: UUID, receive: @escaping (UIImage?) -> Void) {
        let key = key(photo)
        let job = Job(id: id, asset: photo.asset, key: key, side: side, receive: receive)
        if let hit = cache.object(forKey: key) {
            receive(hit.image)
            guard hit.side < side else { return }
            upgrades.append(job)
        } else {
            pending.append(job)
        }
        pump()
    }

    func cancel(_ id: UUID) {
        if let request = active.removeValue(forKey: id) {
            manager.cancelImageRequest(request)
            pump()
        } else {
            pending.removeAll { $0.id == id }
            upgrades.removeAll { $0.id == id }
        }
    }

    // Prefer unfilled cells. Upgrade only cells which survived the fling.
    // Both delivery modes call back once, so each request releases one slot.
    private func pump() {
        let fast = CACurrentMediaTime() < fastUntil
        while active.count < 6 {
            let job: Job
            if !pending.isEmpty { job = pending.removeFirst() }
            else if !fast && !upgrades.isEmpty { job = upgrades.removeFirst() }
            else { break }
            if let hit = cache.object(forKey: job.key), hit.side >= job.side {
                job.receive(hit.image)
                continue
            }
            start(job, quick: fast, fallback: false)
        }
    }

    private func start(_ job: Job, quick: Bool, fallback: Bool) {
        let options = PHImageRequestOptions()
        options.deliveryMode = quick ? .fastFormat : .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        let side = quick ? min(128, job.side) : job.side
        let target = CGSize(width: side, height: side)
        active[job.id] = manager.requestImage(for: job.asset, targetSize: target, contentMode: .aspectFill,
                                               options: options) { image, info in
            let degraded = info?[PHImageResultIsDegradedKey] as? Bool == true
            let complete: (UIImage?) -> Void = { prepared in
                DispatchQueue.main.async {
                    guard self.active.removeValue(forKey: job.id) != nil else { return }
                    if let value = prepared ?? image {
                        let quality = degraded ? 0 : side
                        if let cg = value.cgImage, (self.cache.object(forKey: job.key)?.side ?? -1) < quality {
                            self.cache.setObject(Entry(value, side: quality), forKey: job.key,
                                                 cost: cg.bytesPerRow * cg.height)
                        }
                        job.receive(value)
                        if quick && !fallback && quality < job.side { self.upgrades.append(job) }
                    } else if quick && !fallback {
                        self.upgrades.append(job)
                    } else if !quick && self.cache.object(forKey: job.key) == nil {
                        // iCloud-only assets may still have a local preview.
                        self.start(job, quick: true, fallback: true)
                    } else { job.receive(nil) }
                    self.pump()
                }
            }
            if let image { image.prepareForDisplay(completionHandler: complete) }
            else { complete(nil) }
        }
    }
}
#endif

struct Picture: View {
    let photo: Photo
    var large = false
    var thumbnailSide = 420
    @State private var image: PhotoImage?
    @State private var failed = false
    @State private var token: UUID?
    @State private var request: PHImageRequestID?

    var body: some View {
        GeometryReader { g in
            ZStack {
                Color.secondary.opacity(large ? 0 : 0.09)
                if let image {
                    #if os(iOS)
                    Image(uiImage: image).resizable().allowedDynamicRange(large ? .high : .standard).aspectRatio(contentMode: large ? .fit : .fill)
                    #else
                    Image(nsImage: image).resizable().aspectRatio(contentMode: large ? .fit : .fill)
                    #endif
                } else if failed {
                    if large {
                        Button("照片加载失败，点此重试", action: load).buttonStyle(.bordered)
                    } else { Image(systemName: "icloud.slash") }
                } else if large { ProgressView() }
            }
            .frame(width: g.size.width, height: g.size.height).clipped().contentShape(Rectangle())
        }
        .onAppear(perform: load)
        .onChange(of: thumbnailSide) { _, _ in load() }
        .onChange(of: photo.asset.modificationDate) { _, _ in image = nil; load() }
        .onChange(of: photo.id) { _, _ in image = nil; load() }
        .onDisappear { cancel(); image = nil }
        .accessibilityLabel(photo.date)
    }

    private func cancel() {
        #if os(iOS)
        if !large, let token { ThumbnailLoader.shared.cancel(token) }
        #endif
        token = nil
        if let request { PHImageManager.default().cancelImageRequest(request) }
        request = nil
    }

    private func load() {
        cancel()
        failed = false
        let key = UUID()
        token = key
        #if os(iOS)
        if !large {
            ThumbnailLoader.shared.load(photo, side: thumbnailSide, id: key) { value in
                guard token == key else { return }
                if let value { image = value }
                else { failed = image == nil }
            }
            return
        }
        image = ThumbnailLoader.shared.cached(photo)
        #endif
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = large
        #if os(iOS)
        if large && !photo.video {
            options.preferHDR = true
            let screen = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive }?.screen
            options.targetHDRHeadroom = max(1, screen?.potentialEDRHeadroom ?? 1)
        }
        #endif
        let side: CGFloat = large ? 2560 : CGFloat(thumbnailSide)
        request = PHImageManager.default().requestImage(for: photo.asset, targetSize: CGSize(width: side, height: side),
            contentMode: large ? .aspectFit : .aspectFill, options: options) { value, info in
            let final = (info?[PHImageResultIsDegradedKey] as? Bool) != true
            DispatchQueue.main.async {
                guard key == token else { return }
                if let value {
                    if image == nil || final { image = value }
                }
                if final { failed = image == nil }
            }
        }
    }
}

struct EmptyState: View {
    let icon: String
    let title: String
    let detail: String
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 22, weight: .semibold)).foregroundStyle(.blue)
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding(20)
    }
}

struct BadgedTile: View {
    let photo: Photo
    var selected: Bool? = nil
    var dense = false
    var compact = false
    let thumbnailSide: Int
    var body: some View {
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay { Picture(photo: photo, thumbnailSide: thumbnailSide) }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    if photo.video {
                        Image(systemName: "play.circle")
                        if !dense && selected == nil { Text(photo.duration).font(.system(size: 10, weight: .medium)) }
                    } else if photo.asset.mediaSubtypes.contains(.photoLive) {
                        Image(systemName: "livephoto")
                    }
                    if photo.favorite && selected == nil && !dense { Image(systemName: "heart.fill") }
                }.font(.system(size: compact ? 9 : 13)).foregroundStyle(.white).shadow(radius: 2).padding(compact ? 2 : 6)
                    .opacity(dense && selected != nil ? 0 : 1)
            }
            .overlay(alignment: .bottomTrailing) {
                if let selected {
                    ZStack {
                        Circle().fill(selected ? Color.blue : Color.black.opacity(0.19))
                        Circle().strokeBorder(.white, lineWidth: 1.6)
                        if selected { Image(systemName: "checkmark").font(.system(size: compact ? 8 : 12, weight: .bold)).foregroundStyle(.white) }
                    }.frame(width: compact ? 14 : 24, height: compact ? 14 : 24).padding(compact ? 1 : 5)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .contentShape(Rectangle())
    }
}

struct GridLayout {
    static func columns(_ count: Int, gap: CGFloat = 2) -> [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 0), spacing: gap), count: count)
    }
}

struct ZoomPhoto: View {
    let photo: Photo
    var returning = false
    var tap: () -> Void = {}
    var hold: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var scale: CGFloat = 1
    @GestureState private var magnification: CGFloat = 1

    var body: some View {
        if let hold {
            surface.gesture(LongPressGesture(minimumDuration: 0.32, maximumDistance: 10)
                .onEnded { _ in hold() }.exclusively(before: taps))
        } else {
            surface.gesture(taps)
        }
    }

    private var taps: some Gesture {
        TapGesture(count: 2).onEnded {
            withAnimation(reduced ? nil : .snappy(duration: 0.24)) { scale = scale == 1 ? 2 : 1 }
        }.exclusively(before: TapGesture().onEnded { tap() })
    }

    private var surface: some View {
        Picture(photo: photo, large: true)
            .scaleEffect(returning ? 1 : min(4, max(1, scale * magnification)))
            .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
            .contentShape(Rectangle())
            .gesture(MagnifyGesture()
                .updating($magnification) { value, state, _ in state = value.magnification }
                .onEnded { scale = min(4, max(1, scale * $0.magnification)) })
            .onDisappear { scale = 1 }
    }
}
