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
    // A jump can invalidate hundreds of queued cells at once. Drop the
    // closures immediately and skip their tickets when draining the FIFO.
    private struct Queue {
        private var jobs = [UUID: Job]()
        private var tickets = ArraySlice<UUID>()
        var hasTinyPreview: Bool { tickets.first.flatMap { jobs[$0] }?.side == 64 }
        mutating func append(_ job: Job) {
            jobs[job.id] = job
            tickets.append(job.id)
        }
        mutating func cancel(_ id: UUID) {
            jobs[id] = nil
            if jobs.isEmpty { tickets = [] }
        }
        mutating func next() -> Job? {
            while let id = tickets.popFirst() {
                if let job = jobs.removeValue(forKey: id) { return job }
            }
            return nil
        }
    }
    private var pending = Queue()
    private var upgrades = Queue()
    private var active = [UUID: PHImageRequestID]()
    private var fastUntil = 0.0
    private var wakeup: Task<Void, Never>?

    private init() {
        cache.totalCostLimit = 64 * 1024 * 1024
        cache.countLimit = 900
    }

    func clear() {
        pending = Queue()
        upgrades = Queue()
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
        pending.cancel(id)
        upgrades.cancel(id)
        guard let request = active.removeValue(forKey: id) else { return }
        manager.cancelImageRequest(request)
        // Give the other disappearing cells time to cancel before refilling.
        if active.isEmpty { DispatchQueue.main.async { self.pump() } }
    }

    // Prefer unfilled cells. Upgrade only cells which survived the fling.
    // Both delivery modes call back once, so each request releases one slot.
    private func pump() {
        let fast = CACurrentMediaTime() < fastUntil
        while active.count < 16 {
            if active.count >= 6 && !pending.hasTinyPreview { break }
            guard let job = pending.next() ?? (fast ? nil : upgrades.next()) else { break }
            if let hit = cache.object(forKey: job.key), hit.side >= job.side {
                job.receive(hit.image)
                continue
            }
            let tiny = job.side <= 64
            // fastFormat may return nil even for a local photo that Photos
            // hasn't thumbnailed yet. Ask once for a 64 px rendition here.
            start(job, quick: fast && !tiny, previewOnly: tiny)
        }
    }

    private func start(_ job: Job, quick: Bool, previewOnly: Bool) {
        let options = PHImageRequestOptions()
        options.deliveryMode = quick ? .fastFormat : .highQualityFormat
        options.resizeMode = job.side <= 64 ? .exact : .fast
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
                        let quality = degraded ? min(side, 64) : side
                        if let cg = value.cgImage, (self.cache.object(forKey: job.key)?.side ?? -1) < quality {
                            self.cache.setObject(Entry(value, side: quality), forKey: job.key,
                                                 cost: cg.bytesPerRow * cg.height)
                        }
                        job.receive(value)
                        if quick && !previewOnly && quality < job.side { self.upgrades.append(job) }
                    } else if quick && !previewOnly {
                        self.upgrades.append(job)
                    } else if !quick && self.cache.object(forKey: job.key) == nil {
                        // iCloud-only assets may still have a local preview.
                        self.start(job, quick: true, previewOnly: true)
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

#if os(iOS)
// A dense screen can contain over 400 photos. Give SwiftUI one lazy view
// per row and put decoded previews straight into the corresponding cells.
struct DenseStrip: UIViewRepresentable {
    let photos: ArraySlice<Photo>
    let side: CGFloat
    let selection: Set<String>?
    let open: (Photo) -> Void
    let select: (Photo) -> Void

    final class Cell: UIControl {
        private let picture = UIImageView()
        private let badge = UIImageView()
        private var photo: Photo?
        private var ticket: UUID?
        var action: ((Photo, Bool) -> Void)?
        private var selecting = false
        var side: CGFloat = 0

        override init(frame: CGRect) {
            super.init(frame: frame)
            isAccessibilityElement = true
            picture.backgroundColor = .tertiarySystemFill
            picture.contentMode = .scaleAspectFill
            picture.clipsToBounds = true
            addSubview(picture)
            addSubview(badge)
            addTarget(self, action: #selector(tap(_:event:)), for: .touchUpInside)
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(longPress(_:)))
            hold.minimumPressDuration = 0.3
            addGestureRecognizer(hold)
        }

        required init?(coder: NSCoder) { fatalError() }

        func configure(_ next: Photo, selected: Bool?) {
            if photo?.id != next.id || photo?.asset.modificationDate != next.asset.modificationDate {
                cancel()
                picture.image = nil
                photo = next
                accessibilityLabel = next.date
                if window != nil { load() }
            }
            selecting = selected != nil
            accessibilityTraits = selected == true ? [.button, .selected] : .button
            let symbol = selected.map { $0 ? "checkmark.circle.fill" : "circle" }
                ?? (next.video ? "play.circle" : next.live ? "livephoto" : "")
            badge.image = symbol.isEmpty ? nil : UIImage(systemName: symbol)
            badge.tintColor = selected == true ? .systemBlue : .white
            badge.backgroundColor = selected == true ? .white : .clear
            badge.layer.cornerRadius = selecting ? 7 : 0
            badge.clipsToBounds = true
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            picture.frame = CGRect(x: 0, y: 0, width: side, height: side)
            badge.frame = selecting ? CGRect(x: side - 15, y: side - 15, width: 14, height: 14)
                : CGRect(x: 2, y: side - 11, width: 9, height: 9)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { cancel() }
            else if picture.image == nil { load() }
        }

        private func load() {
            guard let photo, ticket == nil else { return }
            let id = UUID()
            ticket = id
            ThumbnailLoader.shared.load(photo, side: 64, id: id) { [weak self] image in
                guard let self, ticket == id else { return }
                picture.image = image ?? UIImage(systemName: "icloud.slash")
            }
        }

        func cancel() {
            if let ticket { ThumbnailLoader.shared.cancel(ticket) }
            ticket = nil
        }

        @objc private func tap(_ sender: UIControl, event: UIEvent) {
            guard let photo else { return }
            let point = event.allTouches?.first?.location(in: self) ?? .zero
            action?(photo, selecting && badge.frame.insetBy(dx: -2, dy: -2).contains(point))
        }

        @objc private func longPress(_ recognizer: UILongPressGestureRecognizer) {
            if recognizer.state == .began, let photo { action?(photo, true) }
        }

        override func accessibilityActivate() -> Bool {
            guard let photo else { return false }
            action?(photo, selecting)
            return true
        }
    }

    func makeUIView(context: Context) -> UIView { UIView() }

    func updateUIView(_ row: UIView, context: Context) {
        while row.subviews.count < photos.count { row.addSubview(Cell()) }
        while row.subviews.count > photos.count { row.subviews.last?.removeFromSuperview() }
        let cells = row.subviews
        for (column, photo) in photos.enumerated() {
            guard let cell = cells[column] as? Cell else { continue }
            // The gap is visual only. Touches between two tiny images still hit a cell.
            let pitch = side + ThumbnailZoom.gap
            cell.side = side
            cell.frame = CGRect(x: CGFloat(column) * pitch, y: 0, width: pitch, height: pitch)
            cell.action = { photo, toggle in
                if toggle { select(photo) } else { open(photo) }
            }
            cell.configure(photo, selected: selection?.contains(photo.id))
        }
    }

    static func dismantleUIView(_ row: UIView, coordinator: ()) {
        for case let cell as Cell in row.subviews { cell.cancel(); cell.action = nil }
    }
}
#endif
