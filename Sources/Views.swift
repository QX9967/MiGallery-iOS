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
        case .discard: return .red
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
                    Image(uiImage: image).resizable().aspectRatio(contentMode: large ? .fit : .fill)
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
        let side: CGFloat = large ? 2048 : 420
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
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var session: Session
    @State private var readyID: String?
    @GestureState private var offset = CGSize.zero
    init(ids: [String]) { _session = State(initialValue: Session(ids)) }

    private var intent: Mark? { guard session.current == readyID else { return nil }; return Mark.gesture(x: offset.width, y: offset.height) }
    private func decide(_ m: Mark) {
        guard session.current == readyID || m == .keep else { return }
        readyID = nil
        withAnimation(reduced ? nil : .easeOut(duration: 0.18)) {
            session.advance(m, in: &library.choices)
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
                                .padding(16).background(.regularMaterial, in: Capsule()).foregroundStyle(intent.ink)
                        }
                    }
                    .offset(x: reduced ? 0 : offset.width * 0.38, y: reduced ? 0 : offset.height * 0.38)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 14).updating($offset) { value, state, _ in
                        state = value.translation
                    }.onEnded { value in
                        if let m = Mark.gesture(x: value.translation.width, y: value.translation.height) { decide(m) }
                    })
                HStack {
                    ForEach(Mark.allCases) { mark in
                        Button { decide(mark) } label: {
                            VStack(spacing: 6) {
                                Image(systemName: mark.icon).font(.system(size: 20, weight: .medium))
                                Text(mark == .collect ? "左滑归类" : mark == .discard ? "上滑待删除" : "右滑保留")
                                    .font(.subheadline.weight(.medium))
                            }.frame(maxWidth: .infinity, minHeight: 68).contentShape(Rectangle())
                        }.foregroundStyle(mark.ink).disabled(mark != .keep && readyID != id)
                    }
                }
                Text("仅做标记，在「影集」里统一处理").font(.footnote).foregroundStyle(.secondary)
            } else {
                Spacer()
                EmptyState(icon: "checkmark.circle", title: session.current == nil ? "已筛完这一组" : "照片已不可用",
                           detail: "在「影集」的更多菜单里核对待归类和待删除的照片。")
                Button("返回图库") { dismiss() }.buttonStyle(.borderedProminent)
                Spacer()
            }
        }.padding(.vertical, 12).background(.background).interactiveDismissDisabled()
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

struct PhotoBrowser: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var index: Int
    @State private var sorting: Bool
    @State private var review: Mark?
    private let ids: [String]

    init(run: Run) {
        ids = run.ids
        _index = State(initialValue: run.previewIndex ?? 0)
        _sorting = State(initialValue: run.previewIndex == nil)
    }

    @State private var playing = false
    @State private var rotated = false
    @State private var showInfo = false
    private var current: Photo? { library.snapshot.byID[ids[index]] }

    var body: some View {
        if sorting {
            Deck(ids: Array(ids.dropFirst(index)))
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left").frame(width: 44, height: 44)
                    }.accessibilityLabel("返回")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(current?.day?.title(.day) ?? "日期未知").font(.system(size: 17, weight: .medium))
                            .lineLimit(1).minimumScaleFactor(0.78)
                        Text(current?.asset.creationDate?.formatted(date: .omitted, time: .shortened) ?? "")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { playing.toggle() } label: {
                        Image(systemName: playing ? "pause" : "play").frame(width: 44, height: 44)
                    }.disabled(ids.count < 2).accessibilityLabel(playing ? "停止幻灯片" : "播放幻灯片")
                    Button { rotated.toggle() } label: {
                        Image(systemName: "rotate.left").frame(width: 44, height: 44)
                    }.accessibilityLabel("旋转预览").disabled(current?.video == true)
                }.padding(.horizontal, 8).font(.system(size: 20)).buttonStyle(.plain)
                ZStack(alignment: .topLeading) {
                    #if os(iOS)
                    TabView(selection: $index) {
                        ForEach(ids.indices, id: \.self) { position in
                            page(position).tag(position)
                        }
                    }.tabViewStyle(.page(indexDisplayMode: .never))
                    #else
                    page(index)
                    #endif
                    HStack {
                        if current?.asset.mediaSubtypes.contains(.photoLive) == true {
                            Label("实况照片", systemImage: "livephoto")
                        }
                        if let mark = library.choices[ids[index]] {
                            Label(mark.rawValue, systemImage: mark.icon).foregroundStyle(mark.ink)
                        }
                    }.font(.caption).foregroundStyle(.secondary).padding(8)
                        .background(.thinMaterial, in: Capsule()).padding(16).allowsHitTesting(false)
                        .opacity(current?.asset.mediaSubtypes.contains(.photoLive) == true || library.choices[ids[index]] != nil ? 1 : 0)
                }
                toolbar
            }.background(.background)
            .sheet(item: $review) { mark in Review(mark: mark) }
            .onChange(of: index) { _, _ in rotated = false }
            .onChange(of: library.loading) { _, loading in
                if !loading && current == nil { dismiss() }
            }
            .task(id: playing) {
                while playing && !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    index = (index + 1) % ids.count
                }
            }
            .alert("详细信息", isPresented: $showInfo) {
                Button("好", role: .cancel) {}
            } message: {
                if let current {
                    Text("\(current.date)\n\(current.asset.pixelWidth) × \(current.asset.pixelHeight)\n第 \(index + 1) 项，共 \(ids.count) 项")
                }
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            Button { playing = false; sorting = true } label: { tool("筛图", "rectangle.stack") }
            Button { mark(.collect) } label: { tool("添加到", "plus.circle") }
            Button { mark(.keep) } label: { tool("保留", library.choices[ids[index]] == .keep ? "checkmark.circle.fill" : "checkmark.circle") }
            Button { mark(.discard) } label: { tool("删除", "trash") }
            Menu {
                Button("详细信息") { playing = false; showInfo = true }
                Button("待归类") { playing = false; review = .collect }
                Button("待删除") { playing = false; review = .discard }
                Button("取消标记") { playing = false; library.choices.set([ids[index]], to: nil) }
                    .disabled(library.choices[ids[index]] == nil)
            } label: { tool("更多", "ellipsis.circle") }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
        }.buttonStyle(.plain).foregroundStyle(.primary)
            .disabled(current == nil).padding(.horizontal, 7).floatingSurface().padding(.horizontal, 24)
    }

    private func tool(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 21))
            Text(title).font(.system(size: 11, weight: .medium))
        }.frame(maxWidth: .infinity, minHeight: 56).contentShape(Rectangle())
    }

    private func mark(_ mark: Mark) {
        playing = false
        let id = ids[index]
        if mark == .keep && library.choices[id] == .keep { library.choices.set([id], to: nil) }
        else { library.choices.set([id], to: mark) }
        if mark != .keep { review = mark }
    }

    @ViewBuilder private func page(_ position: Int) -> some View {
        if let photo = library.snapshot.byID[ids[position]] {
            GeometryReader { proxy in
                let turn = rotated && position == index
                ZoomPhoto(photo: photo)
                    .frame(width: turn ? proxy.size.height : proxy.size.width,
                           height: turn ? proxy.size.width : proxy.size.height)
                    .rotationEffect(.degrees(turn ? -90 : 0))
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
        } else {
            ContentUnavailableView("照片已不可用", systemImage: "photo")
        }
    }
}

struct ZoomPhoto: View {
    let photo: Photo
    @State private var scale: CGFloat = 1
    @GestureState private var magnification: CGFloat = 1

    var body: some View {
        #if os(iOS)
        if photo.video {
            VideoPreview(photo: photo).id(photo.id)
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
            .onTapGesture(count: 2) { scale = scale == 1 ? 2 : 1 }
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
