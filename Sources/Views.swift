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

extension Mark {
    var ink: Color {
        switch self {
        case .keep: return .primary
        case .collect: return .blue
        }
    }
}

struct Picture: View {
    let photo: Photo
    var large = false
    var onReady: (String) -> Void = { _ in }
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
            .frame(width: g.size.width, height: g.size.height).clipped()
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
                if let value { image = value; onReady(photo.id) }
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

struct Deck: View {
    @EnvironmentObject var library: Library
    let dismiss: () -> Void
    @State private var deletion: Deletion?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var session: Session
    @State private var readyID: String?
    @GestureState private var offset = CGSize.zero
    init(ids: [String], dismiss: @escaping () -> Void) {
        _session = State(initialValue: Session(ids))
        self.dismiss = dismiss
    }

    private var intent: SortAction? { guard session.current == readyID else { return nil }; return SortAction.gesture(x: offset.width, y: offset.height) }
    private func decide(_ m: SortAction) {
        guard session.current == readyID || m == .keep else { return }
        guard let mark = m.mark else {
            if let id = session.current { deletion = Deletion([id]) }
            return
        }
        readyID = nil
        withAnimation(reduced ? nil : .easeOut(duration: 0.18)) {
            session.advance(mark, in: &library.choices)
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button("完成") { dismiss() }.frame(minHeight: 44)
                Spacer()
                Text("\(min(session.index + 1, session.ids.count)) / \(session.ids.count)").monospacedDigit()
                Spacer()
                Button { readyID = nil; session.undo(in: &library.choices) } label: {
                    Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44)
                }.accessibilityLabel("撤销上一步").disabled(!session.canUndo)
            }.padding(.horizontal)
            if let id = session.current, let photo = library.snapshot.byID[id] {
                GeometryReader { proxy in
                    Capsule().fill(.secondary.opacity(0.16)).overlay(alignment: .leading) {
                        Capsule().fill(.blue).frame(width: proxy.size.width * CGFloat(session.index + 1) / CGFloat(session.ids.count))
                    }
                }.frame(height: 3).padding(.horizontal)
                HStack {
                    if photo.favorite { Image(systemName: "heart.fill").foregroundStyle(.red) }
                    Text(photo.date)
                    if let mark = library.choices[id] { Text(mark.rawValue).foregroundStyle(mark.ink) }
                }.font(.subheadline)
                Picture(photo: photo, large: true) { loaded in
                    if loaded == session.current { readyID = loaded }
                }.id(id)
                    .overlay(alignment: .topLeading) {
                        if photo.video {
                            Label(photo.duration, systemImage: "video.fill").font(.caption)
                                .padding(8).background(.regularMaterial, in: Capsule()).padding()
                        }
                    }
                    .overlay {
                        if let intent {
                            Label(intent.rawValue, systemImage: intent.icon).font(.headline)
                                .padding(16).background(.regularMaterial, in: Capsule()).foregroundStyle(intent.mark?.ink ?? .red)
                        }
                    }
                    .offset(x: reduced ? 0 : offset.width * 0.38, y: reduced ? 0 : offset.height * 0.38)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 14).updating($offset) { value, state, _ in
                        if value.startLocation.x > 24 || value.translation.width <= 0 { state = value.translation }
                    }.onEnded { value in
                        if value.startLocation.x <= 24 && value.translation.width > 0 { return }
                        if let m = SortAction.gesture(x: value.translation.width, y: value.translation.height) { decide(m) }
                    })
                HStack {
                    ForEach(SortAction.allCases) { mark in
                        Button { decide(mark) } label: {
                            VStack(spacing: 6) {
                                Image(systemName: mark.icon).font(.system(size: 20, weight: .medium))
                                Text(mark == .collect ? "左滑归类" : mark == .delete ? "上滑删除" : "右滑保留")
                                    .font(.subheadline.weight(.medium))
                            }.frame(maxWidth: .infinity, minHeight: 68).contentShape(Rectangle())
                        }.foregroundStyle(mark.mark?.ink ?? .red).disabled(mark != .keep && readyID != id)
                    }
                }
                Text("归类可稍后处理，上滑删除需确认").font(.footnote).foregroundStyle(.secondary)
            } else {
                Spacer()
                EmptyState(icon: "checkmark.circle", title: session.current == nil ? "已筛完这一组" : "照片已不可用",
                           detail: "在「影集」中处理待归类的照片。")
                Button("返回图库") { dismiss() }.buttonStyle(.borderedProminent)
                Spacer()
            }
        }.padding(.vertical, 12).frame(maxWidth: .infinity, maxHeight: .infinity).background(.background, ignoresSafeAreaEdges: .all)
            .edgeBack(enabled: !library.saving, action: dismiss)
            .modifier(ConfirmDelete(batch: $deletion) { ids in
                if let id = ids.first { session.removed(id); readyID = nil }
            })
            .disabled(library.saving)
    }
}

struct BadgedTile: View {
    let photo: Photo
    let mark: Mark?
    var selected: Bool? = nil
    var dense = false
    var body: some View {
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay { Picture(photo: photo) }
            .overlay(alignment: .topTrailing) {
                if selected == nil, let mark {
                    Image(systemName: mark.icon).font(.system(size: 12, weight: .bold))
                        .foregroundStyle(mark.ink).frame(width: 24, height: 24)
                        .background(.regularMaterial, in: Circle()).padding(4)
                }
            }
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
            .scaleEffect(min(4, max(1, scale * magnification)))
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
