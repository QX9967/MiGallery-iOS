import SwiftUI
@preconcurrency import Photos
#if os(iOS)
import PhotosUI
import AVKit
#endif

struct PhotoBrowser: View {
    @EnvironmentObject private var library: Library
    @Environment(\.accessibilityReduceMotion) private var reduced
    let ids: [String]
    let selecting: Bool
    let locations: ThumbnailLocations
    let canEdit: Bool
    @Environment(\.colorScheme) private var scheme
    @Binding var selection: Set<String>
    let close: () -> Void
    @State private var index: Int
    @State private var landing: PreviewLanding?
    @State private var closing = false
    @State private var adding: AssetBatch?
    @State private var expanded = false
    @State private var playing = false
    @State private var details = false
    @State private var editing: Photo?
    @State private var deletion: AssetBatch?
    @State private var axis: PagingAxis?
    @State private var offset = CGSize.zero
    @GestureState private var dragging = false
    @State private var changingPage = false
    @State private var returningFromMargin = false

    init(run: Run, selecting: Bool, selection: Binding<Set<String>>, locations: ThumbnailLocations, close: @escaping () -> Void) {
        ids = run.ids
        canEdit = !run.memory
        self.selecting = selecting
        self.locations = locations
        _selection = selection
        self.close = close
        _index = State(initialValue: run.previewIndex)
    }

    private var id: String { ids[index] }
    private var current: Photo? { library.snapshot.byID[id] }
    private var fade: Double { !expanded || closing ? 1 : min(1, max(0, offset.height / 220)) }
    private var spring: Animation? { reduced ? nil : .snappy(duration: 0.23) }

    var body: some View {
        GeometryReader { bounds in
            VStack(spacing: 0) {
                header.opacity(max(0, 1 - fade * 1.8))
                viewer
                if !details { toolbar.opacity(max(0, 1 - fade * 1.8)) }
            }
            .frame(width: bounds.size.width, height: details ? bounds.size.height * 0.46 : bounds.size.height)
            .animation(spring, value: details)
        }
        .background { Color.previewCanvas.opacity(1 - fade).ignoresSafeArea() }
        .contentShape(Rectangle())
        .environment(\.colorScheme, selecting && current?.video == true ? .dark : scheme)
        .edgeBack(enabled: !library.saving && !details && editing == nil && adding == nil) { close() }
        .disabled(library.saving || closing)
        .onAppear {
            guard !expanded else { return }
            withAnimation(reduced ? .easeOut(duration: 0.14) : .timingCurve(0.19, 0.82, 0.26, 1, duration: 0.28)) {
                expanded = true
            }
        }
        .sheet(isPresented: $details) { if let current { PhotoDetails(photo: current) } }
        .sheet(item: $adding) { batch in AlbumPicker(batch: batch) }
        .alert("操作未完成", isPresented: Binding(get: { adding == nil && library.message != nil },
                                               set: { if !$0 { library.message = nil } })) {
            Button("知道了", role: .cancel) { library.message = nil }
        } message: { Text(library.message ?? "") }
        #if os(iOS)
        .fullScreenCover(item: $editing) { photo in MediaEditor(photo: photo) }
        #endif
        .modifier(ConfirmDelete(batch: $deletion) { _ in close() })
        .onChange(of: library.loading) { _, loading in
            if !loading && current == nil && !library.saving { close() }
        }
    }

    @ViewBuilder private var header: some View {
        HStack(spacing: 8) {
            Button(action: close) {
                Image(systemName: selecting ? "xmark" : "chevron.left").frame(width: 44, height: 44)
            }.accessibilityLabel("关闭预览")
            if selecting {
                Spacer()
                Text("已选择\(selection.count)项").font(.headline).monospacedDigit()
                Spacer()
                Button { withAnimation(spring) { selection.toggleGroup([id]) } } label: {
                    let selected = selection.contains(id)
                    ZStack {
                        Circle().fill(selected ? Color.blue : .secondary.opacity(0.35))
                        Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5)
                        if selected { Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white) }
                    }.frame(width: 24, height: 24).frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel(selection.contains(id) ? "取消选择" : "选择")
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    Text(current?.day?.title(.day) ?? "日期未知").font(.system(size: 17, weight: .medium))
                        .lineLimit(1).minimumScaleFactor(0.78)
                    Text(current?.asset.creationDate?.formatted(date: .omitted, time: .shortened) ?? "")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if current?.live == true {
                    Button { playing.toggle() } label: {
                        Image(systemName: playing ? "stop" : "play").frame(width: 44, height: 44)
                    }.accessibilityLabel(playing ? "停止实况" : "播放实况")
                }
                #if os(iOS)
                Button {
                    GalleryOrientation.toggle { library.message = "当前窗口无法切换屏幕方向。" }
                } label: {
                    Image(systemName: "rotate.left").frame(width: 44, height: 44)
                }.accessibilityLabel("切换横竖屏")
                #endif
            }
        }.font(.system(size: 20)).buttonStyle(.plain).padding(.horizontal, 10).frame(height: 52)
    }

    private var viewer: some View {
        GeometryReader { g in
            let size = g.size
            ZStack(alignment: .topLeading) {
                if let current {
                    if offset.width != 0 {
                        let direction = offset.width < 0 ? 1 : -1
                        let next = index + direction
                        if ids.indices.contains(next), let photo = library.snapshot.byID[ids[next]] {
                            Picture(photo: photo).id(photo.id)
                                .aspectRatio(CGFloat(photo.asset.pixelWidth) / CGFloat(max(1, photo.asset.pixelHeight)), contentMode: .fit)
                                .frame(width: size.width, height: size.height)
                                .offset(x: CGFloat(direction) * size.width + offset.width)
                        }
                    }
                    let destination = expanded ? landing : thumbnailTransform(in: g.frame(in: .global))
                    media(current)
                        .id(id)
                        .frame(width: size.width, height: size.height)
                        .position(x: size.width / 2, y: size.height / 2)
                        .scaleEffect(destination?.scale ?? (reduced ? 1 : 1 - fade * 0.16))
                        .mask {
                            Rectangle().frame(width: destination?.thumbnail.width ?? size.width,
                                              height: destination?.thumbnail.height ?? size.height)
                        }
                        .offset(destination?.offset ?? CGSize(width: offset.width, height: reduced ? 0 : offset.height))
                        .opacity((closing || !expanded) && destination == nil ? 0 : 1)
                    if current.live {
                        Button { playing.toggle() } label: {
                            Label(playing ? "停止" : "动态照片", systemImage: "livephoto")
                                .font(.caption).padding(.vertical, 5).padding(.horizontal, 9)
                                .background(.thinMaterial, in: Capsule())
                                .overlay(Capsule().stroke(.secondary.opacity(0.18)))
                        }.buttonStyle(.plain).foregroundStyle(.secondary)
                            .padding(.horizontal, 20).padding(.top, 12).opacity(1 - fade)
                    }
                } else {
                    ContentUnavailableView("项目已不可用", systemImage: "photo")
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .simultaneousGesture(drag(viewport: g.frame(in: .global)))
            .onChange(of: dragging) { _, active in
                if !active && !changingPage && !closing && axis != nil { resetDrag() }
            }
            .accessibilityAction(named: "上一项") { changePage(-1) }
            .accessibilityAction(named: "下一项") { changePage(1) }
        }
    }

    @ViewBuilder private func media(_ photo: Photo) -> some View {
        #if os(iOS)
        if photo.live && playing {
            ZStack {
                Picture(photo: photo, large: true)
                LivePlayback(photo: photo, playing: $playing)
            }
        } else if photo.video && selecting {
            SelectionMovie(photo: photo, controlsOpacity: max(0, 1 - fade * 1.8))
        } else { ZoomPhoto(photo: photo, returning: closing) }
        #else
        ZoomPhoto(photo: photo, returning: closing)
        #endif
    }

    // A single drag owns both axes. A vertical pull never drives a horizontal pager.
    private func drag(viewport: CGRect) -> some Gesture {
        let width = viewport.width
        let height = viewport.height
        return DragGesture(minimumDistance: 10, coordinateSpace: .local)
            .updating($dragging) { _, flag, _ in flag = true }
            .onChanged { value in
                guard !changingPage, !closing else { return }
                if value.startLocation.x <= 24 && value.translation.width > 0 && axis == nil { return }
                if current?.video == true && value.startLocation.y > height - 84 { return }
                let v = value.translation
                if axis == nil {
                    axis = PagingAxis.lock(x: v.width, y: v.height)
                    if axis == .horizontal, v.width > 0, let photo = current {
                        let w = CGFloat(max(1, photo.asset.pixelWidth))
                        let h = CGFloat(max(1, photo.asset.pixelHeight))
                        let scale = min(width / w, height / h)
                        let frame = CGRect(x: (width - w * scale) / 2, y: (height - h * scale) / 2,
                                           width: w * scale, height: h * scale)
                        returningFromMargin = !frame.contains(value.startLocation)
                    }
                }
                if returningFromMargin { return }
                if axis == .vertical {
                    offset = CGSize(width: 0, height: v.height < 0 ? v.height * 0.3 : v.height)
                } else if axis == .horizontal {
                    let outside = (index == 0 && v.width > 0) || (index == ids.count - 1 && v.width < 0)
                    offset = CGSize(width: outside ? v.width * 0.22 : v.width, height: 0)
                }
            }.onEnded { value in
                guard !changingPage, !closing else { return }
                let v = value.translation
                let predicted = value.predictedEndTranslation
                if returningFromMargin {
                    if GallerySwipe.direction(v, predicted: predicted) == -1 { returnToGrid(viewport: viewport) }
                    else { resetDrag() }
                    return
                }
                if axis == .vertical, let action = PreviewSwipe.resolve(x: 0, y: v.height, predictedY: predicted.height) {
                    if action == .close {
                        returnToGrid(viewport: viewport)
                        return
                    }
                    playing = false
                    details = true
                } else if axis == .horizontal && abs(v.width) > 20 &&
                            (abs(v.width) > width * 0.23 || abs(predicted.width) > width * 0.48) {
                    let direction = v.width < 0 ? 1 : -1
                    if ids.indices.contains(index + direction) {
                        changingPage = true
                        axis = nil
                        withAnimation(reduced ? nil : .easeOut(duration: 0.16), completionCriteria: .logicallyComplete) {
                            offset.width = -CGFloat(direction) * width
                        } completion: { changePage(direction) }
                        return
                    }
                }
                resetDrag()
            }
    }

    private func thumbnailTransform(in viewport: CGRect) -> PreviewLanding? {
        guard !reduced, let photo = current, let tile = locations.visible(id) else { return nil }
        let pixels = CGSize(width: photo.asset.pixelWidth, height: photo.asset.pixelHeight)
        return PreviewLanding(image: pixels, viewer: viewport, thumbnail: tile)
    }

    private func returnToGrid(viewport: CGRect) {
        axis = nil
        let target = thumbnailTransform(in: viewport)
        // Animate the already displayed image from its current drag offset. Only
        // remove the overlay once the image has reached the grid.
        let motion = target == nil ? Animation.easeOut(duration: 0.15)
            : .timingCurve(0.18, 0.78, 0.28, 1, duration: 0.26)
        withAnimation(motion, completionCriteria: .removed) {
            closing = true
            landing = target
            if target == nil && !reduced { offset.height += 80 }
        } completion: { close() }
    }

    private func changePage(_ direction: Int) {
        guard ids.indices.contains(index + direction) else { return }
        playing = false
        offset = .zero
        index += direction
        locations.focus = ids[index]
        changingPage = false
    }

    private func resetDrag() {
        axis = nil
        returningFromMargin = false
        withAnimation(spring) { offset = .zero }
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            if !selecting {
                if canEdit {
                    Button { playing = false; editing = current } label: { tool("编辑", "slider.horizontal.3") }
                }
                Button {
                    playing = false
                    adding = AssetBatch([id])
                } label: { tool("添加到", "plus.circle") }
            }
            Button {
                if let current { Task { await library.toggleFavorite(current) } }
            } label: {
                let liked = current?.favorite == true
                tool(liked ? "取消收藏" : "收藏", liked ? "heart.fill" : "heart").foregroundStyle(liked ? Color.red : .primary)
            }.disabled(library.loading)
            if !selecting {
                Button { playing = false; deletion = AssetBatch([id]) } label: { tool("删除", "trash") }
                Button { playing = false; details = true } label: { tool("详情", "info.circle") }
            }
        }.buttonStyle(.plain).foregroundStyle(.primary)
            .disabled(current == nil || changingPage)
            .padding(.horizontal, 7).frame(width: selecting ? 104 : nil)
            .floatingSurface().padding(.horizontal, 22)
    }

    private func tool(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 21))
            Text(title).font(.system(size: 11, weight: .medium))
        }.frame(maxWidth: .infinity, minHeight: 56).contentShape(Rectangle())
    }
}

private extension Color {
    #if os(iOS)
    static let previewCanvas = Color(uiColor: .systemBackground)
    #else
    static let previewCanvas = Color(nsColor: .windowBackgroundColor)
    #endif
}

#if os(iOS)
private struct LivePlayback: UIViewRepresentable {
    let photo: Photo
    @Binding var playing: Bool
    @EnvironmentObject private var library: Library

    final class Coordinator: NSObject, PHLivePhotoViewDelegate {
        var request: PHImageRequestID?
        var active = true
        var finish: () -> Void
        init(finish: @escaping () -> Void) { self.finish = finish }
        func livePhotoView(_ livePhotoView: PHLivePhotoView, didEndPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
            if active { finish() }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator { playing = false } }

    func makeUIView(context: Context) -> PHLivePhotoView {
        let view = PHLivePhotoView()
        let coordinator = context.coordinator
        view.delegate = coordinator
        view.contentMode = .scaleAspectFit
        view.isUserInteractionEnabled = false
        let options = PHLivePhotoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.preferHDR = true
        coordinator.request = PHImageManager.default().requestLivePhoto(for: photo.asset,
            targetSize: CGSize(width: 1920, height: 1920), contentMode: .aspectFit, options: options) { [weak view, weak coordinator] live, info in
            if info?[PHImageResultIsDegradedKey] as? Bool == true { return }
            DispatchQueue.main.async {
                guard let view, let coordinator, coordinator.active else { return }
                guard let live else {
                    coordinator.finish()
                    library.message = "无法加载实况照片，请检查网络或原件。"
                    return
                }
                view.livePhoto = live
                view.startPlayback(with: .full)
            }
        }
        return view
    }
    func updateUIView(_ view: PHLivePhotoView, context: Context) {}
    static func dismantleUIView(_ view: PHLivePhotoView, coordinator: Coordinator) {
        coordinator.active = false
        view.delegate = nil
        if let request = coordinator.request { PHImageManager.default().cancelImageRequest(request) }
        view.stopPlayback()
    }
}

struct MovieSurface: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }
    let player: AVPlayer
    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) {
        (view.layer as? AVPlayerLayer)?.player = player
    }
}

private struct SelectionMovie: View {
    let photo: Photo
    let controlsOpacity: Double
    @State private var player: AVPlayer?
    @State private var request: PHImageRequestID?
    @State private var paused = false
    @State private var muted = true
    @State private var position = 0.0
    @State private var seeking = false
    @State private var failed = false
    @State private var token = UUID()

    var body: some View {
        ZStack(alignment: .bottom) {
            if let player {
                MovieSurface(player: player)
                HStack(spacing: 12) {
                    Button {
                        if paused {
                            if position >= photo.asset.duration - 0.15 { player.seek(to: .zero) }
                            player.play()
                        } else { player.pause() }
                        paused.toggle()
                    } label: { Image(systemName: paused ? "play.fill" : "pause.fill").frame(width: 36, height: 44) }
                    .accessibilityLabel(paused ? "播放" : "暂停")
                    Slider(value: $position, in: 0...max(0.1, photo.asset.duration)) { active in
                        seeking = active
                        if active { player.pause() }
                        else {
                            player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
                            if !paused { player.play() }
                        }
                    }.accessibilityLabel("播放进度").tint(.secondary)
                    Button { muted.toggle(); player.isMuted = muted } label: {
                        Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 36, height: 44)
                    }.accessibilityLabel(muted ? "开启声音" : "静音")
                }.buttonStyle(.plain).padding(.horizontal, 12).floatingSurface().padding(22).opacity(controlsOpacity)
                    .onReceive(Timer.publish(every: 0.18, on: .main, in: .common).autoconnect()) { _ in
                        let time = player.currentTime().seconds
                        guard !seeking, time.isFinite else { return }
                        position = min(max(time, 0), photo.asset.duration)
                        if player.rate == 0 && time >= photo.asset.duration - 0.15 { paused = true }
                    }
            } else {
                Picture(photo: photo, large: true).overlay {
                    if failed { Button("重新加载视频", action: load).buttonStyle(.bordered) }
                    else { ProgressView() }
                }
            }
        }
        .onAppear(perform: load)
        .onDisappear {
            token = UUID()
            if let request { PHImageManager.default().cancelImageRequest(request) }
            player?.pause()
            player = nil
        }
    }

    private func load() {
        let key = UUID()
        token = key
        failed = false
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        request = PHImageManager.default().requestPlayerItem(forVideo: photo.asset, options: options) { item, _ in
            DispatchQueue.main.async {
                guard key == token else { return }
                guard let item else { failed = true; return }
                let movie = AVPlayer(playerItem: item)
                movie.isMuted = muted
                player = movie
                movie.play()
            }
        }
    }
}
#endif
