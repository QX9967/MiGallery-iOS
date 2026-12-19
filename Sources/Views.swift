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
// Reuse the thumbnail already visible on screen for the first frame of a
// zoom transition. Full-resolution and HDR requests still come from PhotoKit.
@MainActor
enum ThumbnailCache {
    static let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 96
        return cache
    }()
    static func key(_ photo: Photo) -> NSString {
        "\(photo.id)-\(photo.asset.modificationDate?.timeIntervalSince1970 ?? 0)" as NSString
    }
}
#endif

struct Picture: View {
    let photo: Photo
    var large = false
    @State private var image: PhotoImage?
    @State private var failed = false
    @State private var token = UUID()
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
        .onChange(of: photo.asset.modificationDate) { _, _ in
            if let request { PHImageManager.default().cancelImageRequest(request) }
            load()
        }
        .onDisappear {
            token = UUID()
            if let request { PHImageManager.default().cancelImageRequest(request) }
            image = nil
        }
        .accessibilityLabel(photo.date)
    }

    private func load() {
        failed = false
        let key = UUID()
        token = key
        #if os(iOS)
        let cacheKey = ThumbnailCache.key(photo)
        if let thumbnail = ThumbnailCache.images.object(forKey: cacheKey) {
            image = thumbnail
            if !large { return }
        }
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
        let side: CGFloat = large ? 2560 : 420
        request = PHImageManager.default().requestImage(for: photo.asset, targetSize: CGSize(width: side, height: side),
            contentMode: large ? .aspectFit : .aspectFill, options: options) { value, info in
            let final = (info?[PHImageResultIsDegradedKey] as? Bool) != true
            DispatchQueue.main.async {
                guard key == token else { return }
                if let value {
                    #if os(iOS)
                    if !large && final, let cg = value.cgImage {
                        ThumbnailCache.images.setObject(value, forKey: cacheKey, cost: cg.bytesPerRow * cg.height)
                    }
                    #endif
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
    var body: some View {
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay { Picture(photo: photo) }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    if photo.video {
                        Image(systemName: "play.circle")
                        if !dense && selected == nil { Text(photo.duration).font(.system(size: 10, weight: .medium)) }
                    } else if photo.asset.mediaSubtypes.contains(.photoLive) {
                        Image(systemName: "livephoto")
                    }
                    if photo.favorite && selected == nil && !dense { Image(systemName: "heart.fill") }
                }.font(.system(size: 13)).foregroundStyle(.white).shadow(radius: 2).padding(6)
                    .opacity(dense && selected != nil ? 0 : 1)
            }
            .overlay(alignment: .bottomTrailing) {
                if let selected {
                    ZStack {
                        Circle().fill(selected ? Color.blue : Color.black.opacity(0.19))
                        Circle().strokeBorder(.white, lineWidth: 1.6)
                        if selected { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white) }
                    }.frame(width: 24, height: 24).padding(5)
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
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var scale: CGFloat = 1
    @GestureState private var magnification: CGFloat = 1

    var body: some View {
        #if os(iOS)
        if photo.video {
            VideoPreview(photo: photo).id(photo.asset.modificationDate)
        } else { image }
        #else
        image
        #endif
    }

    private var image: some View {
        Picture(photo: photo, large: true)
            .scaleEffect(returning ? 1 : min(4, max(1, scale * magnification)))
            .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
            .contentShape(Rectangle())
            .gesture(MagnifyGesture()
                .updating($magnification) { value, state, _ in state = value.magnification }
                .onEnded { scale = min(4, max(1, scale * $0.magnification)) })
            .onTapGesture(count: 2) {
                withAnimation(reduced ? nil : .snappy(duration: 0.24)) { scale = scale == 1 ? 2 : 1 }
            }
            .onDisappear { scale = 1 }
    }
}

#if os(iOS)
private struct VideoPreview: View {
    let photo: Photo
    @State private var player: AVPlayer?
    @State private var request: PHImageRequestID?
    @State private var failed = false
    @State private var token = UUID()

    var body: some View {
        ZStack {
            if let player {
                VideoPlayer(player: player)
            } else {
                Picture(photo: photo, large: true)
                if request != nil {
                    ProgressView().padding().background(.regularMaterial, in: Circle())
                } else {
                    Button(action: play) {
                        Image(systemName: failed ? "arrow.clockwise" : "play.fill")
                            .font(.title2).frame(width: 60, height: 60).background(.regularMaterial, in: Circle())
                    }.accessibilityLabel(failed ? "重新加载视频" : "播放视频")
                }
            }
        }.onDisappear {
            token = UUID()
            player?.pause()
            player = nil
            if let request { PHImageManager.default().cancelImageRequest(request) }
            request = nil
        }
    }

    private func play() {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        let key = UUID()
        token = key
        request = PHImageManager.default().requestPlayerItem(forVideo: photo.asset, options: options) { item, _ in
            DispatchQueue.main.async {
                guard token == key else { return }
                request = nil
                guard let item else { failed = true; return }
                player = AVPlayer(playerItem: item)
                player?.play()
            }
        }
    }
}
#endif
