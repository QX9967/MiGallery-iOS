import SwiftUI
@preconcurrency import Photos
#if os(iOS)
import PhotosUI
import AVKit
#endif

struct RestoreOriginalButton: View {
    let photo: Photo
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(photo.restoreTitle)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color(red: 0.62, green: 0.08, blue: 0.13))
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(minHeight: 44).contentShape(Rectangle())
        }
    }
}

struct RestoreOriginal: ViewModifier {
    @Binding var target: Photo?
    var onSuccess: () -> Void = {}
    @EnvironmentObject private var library: Library
    @State private var restoring = false
    @State private var failure: String?

    func body(content: Content) -> some View {
        content.disabled(restoring)
            .overlay {
                if restoring {
                    ZStack {
                        Color.black.opacity(0.2).ignoresSafeArea()
                        ProgressView("正在恢复原件").padding(22).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                    }
                }
            }
            .alert((target?.restoreTitle ?? "恢复原件") + "？", isPresented: Binding(
                get: { target != nil }, set: { if !$0 { target = nil } }
            ), presenting: target) { photo in
                Button("取消", role: .cancel) {}
                Button(photo.restoreTitle, role: .destructive) {
                    restoring = true
                    Task {
                        defer { restoring = false }
                        do {
                            try await library.restoreOriginal(photo)
                            onSuccess()
                        } catch {
                            if (error as? PHPhotosError)?.code != .userCancelled {
                                failure = error.localizedDescription
                            }
                        }
                    }
                }
            } message: { _ in
                Text("将移除这项内容在系统图库中已保存的全部编辑，包括裁切和调色。当前未保存的更改也会丢失。")
            }
            .alert("无法恢复原件", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("知道了", role: .cancel) {}
            } message: { Text(failure ?? "") }
    }
}

struct PhotoBrowser: View {
    @EnvironmentObject private var library: Library
    @Environment(\.accessibilityReduceMotion) private var reduced
    let ids: [String]
    let selecting: Bool
    let locations: ThumbnailLocations
    let canEdit: Bool
    @Binding var selection: Set<String>
    let close: () -> Void
    @State private var index: Int
    @State private var landing: PreviewLanding?
    @State private var closing = false
    @State private var adding: AssetBatch?
    @State private var expanded = false
    @State private var playing = false
    @State private var immersive = false
    @State private var sharing = false
    #if os(iOS)
    @State private var movie = PreviewMovie()
    @Environment(\.scenePhase) private var phase
    #endif
    @State private var details = false
    @State private var editing: Photo?
    @State private var restoreTarget: Photo?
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
            ZStack {
                viewer.ignoresSafeArea()
                if !immersive {
                    floatingControls(compact: bounds.size.height < 420)
                        .opacity(max(0, 1 - fade * 1.8))
                        .allowsHitTesting(!closing && axis == nil)
                        .transition(.opacity)
                }
            }
            .frame(width: bounds.size.width, height: details ? bounds.size.height * 0.46 : bounds.size.height)
            .animation(spring, value: details)
        }
        .background { (immersive ? Color.black : Color.white).opacity(1 - fade).ignoresSafeArea() }
        .contentShape(Rectangle())
        .environment(\.colorScheme, .light)
        #if os(iOS)
        .statusBarHidden(immersive)
        .persistentSystemOverlays(immersive ? .hidden : .automatic)
        .sheet(isPresented: $sharing) { if let current { ShareSelection(photos: [current]) } }
        .onChange(of: id, initial: true) { _, _ in
            movie.reset()
            if selecting, let current, current.video { movie.toggle(current, library: library) }
        }
        .onChange(of: phase) { _, next in if next == .background { pauseMedia() } }
        .onChange(of: details || sharing || editing != nil || adding != nil) { _, shown in
            if shown { pauseMedia() }
        }
        .onChange(of: current?.asset.modificationDate) { _, _ in movie.reset() }
        .onDisappear { movie.reset() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            if note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
                pauseMedia()
            }
        }
        #endif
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
        .onChange(of: library.loading) { _, loading in
            if !loading && current == nil && !library.saving { close() }
        }
        .modifier(RestoreOriginal(target: $restoreTarget))
    }

    private func floatingControls(compact: Bool) -> some View {
        VStack(spacing: 0) {
            header
                .background {
                    LinearGradient(colors: [.white.opacity(0.98), .white.opacity(0.88), .white.opacity(0.45)],
                                   startPoint: .top, endPoint: .bottom)
                        .background(.ultraThinMaterial).ignoresSafeArea(edges: .top)
                }
            if current?.live == true {
                Button { playing.toggle() } label: {
                    Label(playing ? "停止" : "动态照片", systemImage: "livephoto")
                        .font(.caption).padding(.vertical, 7).padding(.horizontal, 11)
                        .background(.regularMaterial, in: Capsule())
                }.buttonStyle(.plain).padding(.top, 10)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 18)
            }
            Spacer(minLength: 0)
            if !details {
                #if os(iOS)
                if let current, current.video {
                    MovieControls(photo: current, movie: movie)
                        .padding(.horizontal, 24).padding(.bottom, compact ? 8 : 20)
                }
                #endif
                toolbar.padding(.bottom, 2)
            }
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
                if canEdit, let current, current.canRestore {
                    RestoreOriginalButton(photo: current) {
                        pauseMedia()
                        restoreTarget = current
                    }.disabled(changingPage || library.loading)
                }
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

    private func toggleChrome() {
        guard !changingPage && !closing && axis == nil else { return }
        withAnimation(reduced ? nil : .easeInOut(duration: 0.18)) { immersive.toggle() }
    }

    private func pauseMedia() {
        playing = false
        #if os(iOS)
        movie.pause()
        #endif
    }

    @ViewBuilder private func media(_ photo: Photo) -> some View {
        #if os(iOS)
        if photo.live {
            ZStack {
                ZoomPhoto(photo: photo, returning: closing, tap: toggleChrome, hold: {
                    guard !playing, !changingPage, !closing, axis == nil, !details else { return }
                    playing = true
                })
                if playing {
                    LivePlayback(photo: photo, playing: $playing).allowsHitTesting(false)
                }
            }
        } else if photo.video {
            ZStack {
                if let player = movie.player {
                    MovieSurface(player: player)
                        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: player.currentItem)) { _ in movie.pause() }
                        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: player.currentItem)) { _ in
                            movie.reset()
                            library.message = "视频播放失败，请重新加载。"
                        }
                } else { Picture(photo: photo, large: true) }
            }.contentShape(Rectangle()).onTapGesture(perform: toggleChrome)
        } else { ZoomPhoto(photo: photo, returning: closing, tap: toggleChrome) }
        #else
        ZoomPhoto(photo: photo, returning: closing, tap: toggleChrome)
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
                Button { sharing = true } label: { tool("发送", "square.and.arrow.up") }
                if canEdit {
                    Button { pauseMedia(); editing = current } label: {
                        let video = current?.video == true
                        tool(video ? "剪辑" : "编辑", video ? "scissors" : "slider.horizontal.3")
                    }
                }
            }
            Button {
                if let current { Task { await library.toggleFavorite(current) } }
            } label: {
                let liked = current?.favorite == true
                tool(liked ? "取消收藏" : "收藏", liked ? "heart.fill" : "heart").foregroundStyle(liked ? Color.red : .primary)
            }.disabled(library.loading)
            if !selecting {
                Button {
                    let ids = [id]
                    pauseMedia()
                    Task {
                        if await library.apply(ids, to: .delete) { close() }
                    }
                } label: { tool("删除", "trash") }
                .disabled(library.loading)
                Menu {
                    Button("添加到", systemImage: "plus.circle") { adding = AssetBatch([id]) }
                    Button("详情", systemImage: "info.circle") { details = true }
                } label: { tool("更多", "ellipsis.circle") }.menuStyle(.button).menuIndicator(.hidden)
            }
        }.buttonStyle(.plain).foregroundStyle(.primary)
            .disabled(current == nil || changingPage)
            .padding(.horizontal, 7).frame(width: selecting ? 104 : nil)
            .background(.white.opacity(0.81), in: Capsule()).floatingSurface().padding(.horizontal, 24)
    }

    private func tool(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 21))
            Text(title).font(.system(size: 11, weight: .medium))
        }.frame(maxWidth: .infinity, minHeight: 56).contentShape(Rectangle())
    }
}

#if os(iOS)
private struct LivePlayback: UIViewRepresentable {
    let photo: Photo
    @Binding var playing: Bool
    @EnvironmentObject private var library: Library

    final class Coordinator: NSObject, PHLivePhotoViewDelegate {
        var request: PHImageRequestID?
        var active = true
        let audioID = UUID()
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
                do { try GalleryAudio.activate(coordinator.audioID) }
                catch {
                    coordinator.finish()
                    library.message = "无法启用实况声音，请检查音频输出。"
                    return
                }
                view.isMuted = false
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
        GalleryAudio.release(coordinator.audioID)
    }
}

struct MovieSurface: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }
    let player: AVPlayer
    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) {
        guard let layer = view.layer as? AVPlayerLayer else { return }
        view.isOpaque = false
        view.backgroundColor = .clear
        layer.backgroundColor = UIColor.clear.cgColor
        layer.videoGravity = .resizeAspect
        if layer.player !== player { layer.player = player }
    }
}

// Playback belongs to the visible player. Dismissing an older view must not
// deactivate the session of a newer video, Live Photo or editor preview.
@MainActor
enum GalleryAudio {
    private static var owner: UUID?

    static func activate(_ token: UUID) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .moviePlayback)
        try session.setActive(true)
        owner = token
    }

    static func release(_ token: UUID) {
        guard owner == token else { return }
        owner = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

@MainActor @Observable
private final class PreviewMovie {
    private(set) var player: AVPlayer?
    private(set) var paused = true
    private(set) var muted = false
    private(set) var loading = false
    private(set) var position = 0.0
    private var seekOrigin: Double?
    var seeking: Bool { seekOrigin != nil }
    private var request: PHImageRequestID?
    private var observer: Any?
    private var token = UUID()
    private var resume = false

    func toggle(_ photo: Photo, library: Library) {
        guard !loading else { return }
        if !paused { pause(); return }
        if let player {
            if position >= photo.asset.duration - 0.08 { player.seek(to: .zero); position = 0 }
            play(player, library: library)
            return
        }
        load(photo, library: library, autoplay: true)
    }

    private func load(_ photo: Photo, library: Library, autoplay: Bool) {
        loading = true
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        let key = token
        request = PHImageManager.default().requestPlayerItem(forVideo: photo.asset, options: options) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self, self.token == key else { return }
                self.request = nil
                self.loading = false
                guard let item else { library.message = "视频加载失败，请检查网络或原件。"; return }
                let player = AVPlayer(playerItem: item)
                self.player = player
                if self.position > 0 {
                    player.seek(to: CMTime(seconds: self.position, preferredTimescale: 600),
                                toleranceBefore: .zero, toleranceAfter: .zero)
                }
                self.observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
                    MainActor.assumeIsolated {
                        guard let self, self.token == key, !self.seeking, !self.paused, time.seconds.isFinite else { return }
                        self.position = min(photo.asset.duration, max(0, time.seconds))
                    }
                }
                if autoplay { self.play(player, library: library) }
            }
        }
    }

    private func play(_ player: AVPlayer, library: Library) {
        do { try GalleryAudio.activate(token) }
        catch { library.message = "无法启用音频，请检查当前音频输出后重试。"; return }
        player.volume = 1
        player.isMuted = muted
        paused = false
        player.play()
    }

    func pause() {
        if loading {
            if let request { PHImageManager.default().cancelImageRequest(request) }
            request = nil
            token = UUID()
            loading = false
        }
        player?.pause()
        paused = true
        resume = false
        GalleryAudio.release(token)
    }

    func reset() {
        pause()
        if let observer { player?.removeTimeObserver(observer) }
        observer = nil
        player = nil
        token = UUID()
        position = 0
        seekOrigin = nil
        muted = false
    }

    func mute() {
        muted.toggle()
        player?.isMuted = muted
    }

    func scrub(translation: Double, width: Double, duration: Double) {
        guard !loading else { return }
        if seekOrigin == nil {
            seekOrigin = position
            resume = !paused
            player?.pause()
        }
        position = MovieScrub.position(from: seekOrigin ?? position, translation: translation,
                                       width: width, duration: duration)
        player?.seek(to: CMTime(seconds: position, preferredTimescale: 600))
    }

    func finishSeeking(_ photo: Photo, library: Library) {
        guard seeking else { return }
        seekOrigin = nil
        if let player {
            player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
            if resume { player.play() }
        } else { load(photo, library: library, autoplay: resume) }
        resume = false
    }
}

private struct MovieControls: View {
    let photo: Photo
    let movie: PreviewMovie
    @GestureState private var dragging = false
    @EnvironmentObject private var library: Library

    var body: some View {
        HStack(spacing: 7) {
            Button { movie.toggle(photo, library: library) } label: {
                if movie.loading { ProgressView().frame(width: 44, height: 44) }
                else {
                    Image(systemName: movie.paused ? "play.fill" : "pause.fill")
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
            }.accessibilityLabel(movie.paused ? "播放视频" : "暂停视频")
            progress
            Button { movie.mute() } label: {
                Image(systemName: movie.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel(movie.muted ? "开启声音" : "静音")
        }
        .foregroundStyle(Color(white: 0.36)).font(.system(size: 17))
        .buttonStyle(.plain).padding(.horizontal, 6)
        .background(.white.opacity(0.84), in: Capsule()).floatingSurface()
    }

    private var progress: some View {
        let duration = max(0.01, photo.asset.duration)
        return GeometryReader { g in
            let width = max(1, g.size.width)
            Capsule().fill(.black.opacity(0.14)).frame(height: movie.seeking ? 9 : 6)
                .overlay(alignment: .leading) {
                    Capsule().fill(.black.opacity(0.4)).frame(width: width * min(1, movie.position / duration))
                }
                .frame(height: 44).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 3)
                    .updating($dragging) { _, active, _ in active = true }
                    .onChanged { value in
                        movie.scrub(translation: value.translation.width, width: width, duration: duration)
                    }.onEnded { _ in movie.finishSeeking(photo, library: library) })
                .onChange(of: dragging) { _, active in
                    if !active { movie.finishSeeking(photo, library: library) }
                }
        }.frame(height: 44)
            .accessibilityElement().accessibilityLabel("播放进度")
            .accessibilityValue(String(format: "%.1f 秒，共 %.1f 秒", movie.position, duration))
            .accessibilityAdjustableAction { direction in
                movie.scrub(translation: direction == .increment ? 5 : -5, width: duration, duration: duration)
                movie.finishSeeking(photo, library: library)
            }
    }
}
#endif
