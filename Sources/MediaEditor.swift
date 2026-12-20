#if os(iOS)
import SwiftUI
@preconcurrency import AVFoundation
import PhotosUI
import CoreImage

private struct EditSession: Equatable {
    var edit = MediaAdjustments()
    var project: MovieProject?
    var videoCopy = false
}

struct MediaEditor: View {
    let photo: Photo
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var panel: EditPanel
    @State private var history = EditHistory(EditSession())
    @State private var source: EditSource?
    @State private var base: MovieProject?
    @State private var position = 0.0
    @State private var sampleTime: Double?
    @State private var scrubbing = false
    @State private var frame: CIImage?
    @State private var styleResponse: StyleResponse?
    @State private var preview: CGImage?
    @State private var original: CGImage?
    @State private var player: AVPlayer?
    @State private var observer: Any?
    @State private var audioTracks = [AVAssetTrack]()
    @State private var originalFrame: CIImage?
    @State private var busy: String?
    @State private var problem: String?
    @State private var initialError = false
    @State private var revision = 0
    @State private var loadingFrame = false
    @State private var beforeMute = 1.0
    @State private var comparing = false
    @State private var customizingLook = false
    @State private var trimming = false
    @State private var discard = false
    @State private var musicPicker = false
    @State private var clipPicker = false
    @State private var clip: PhotosPickerItem?
    @State private var entry = ""
    @State private var askingText = false
    @State private var stickers = false
    @State private var tool = EditorMark.Tool.pen
    @State private var ink = 0
    @State private var width = 0.012
    @State private var dragBase: MediaAdjustments?
    @State private var moving: Int?
    @State private var audioID = UUID()
    @State private var cropInteracting = false
    @State private var screenRatio = 9.0 / 19.5
    @State private var pendingRender: RenderKey?
    @State private var rendering = false
    @State private var tracking = false

    init(photo: Photo) {
        self.photo = photo
        _panel = State(initialValue: photo.live ? .live : photo.video ? .movie : .adjust)
    }

    private var edit: MediaAdjustments { history.value.edit }
    private var binding: Binding<MediaAdjustments> {
        Binding(get: { edit }, set: { new in change { $0.edit = new } })
    }
    private var movie: MovieProject? { history.value.project ?? base }
    private var changed: Bool {
        var value = history.value
        if value.edit.look.isNeutral { value.edit.look = PhotoLook() }
        if value.edit.autoIntensity == 0 { value.edit.setAutomatic(nil) }
        return value != EditSession()
    }
    private var crop: Bool { panel == .crop || panel == .format }
    private var compact: Bool { verticalSize == .compact }
    private var videoCopy: Bool { history.value.videoCopy || (photo.live && (edit.start > 0 || edit.end != nil)) }
    private var previewEdit: MediaAdjustments {
        var value = edit
        if !value.look.isNeutral { value.styleResponse = styleResponse }
        if photo.live, !videoCopy, let still = source?.still {
            value.ratio = still.extent.width / still.extent.height
        }
        return value
    }
    private var animation: Animation? { reduced ? nil : .snappy(duration: 0.22) }

    var body: some View {
        layout
            .buttonStyle(.plain).foregroundStyle(.black).tint(.black)
            .background(Color(white: 0.95).ignoresSafeArea())
            .preferredColorScheme(.light)
            .disabled(busy != nil)
            .interactiveDismissDisabled(changed || busy != nil)
            .edgeBack(enabled: busy == nil && !crop && panel != .mark && panel != .live && panel != .looks && !photo.video) { cancel() }
            .overlay {
                if let busy {
                    ZStack {
                        Color.black.opacity(0.24).ignoresSafeArea()
                        ProgressView(busy).padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                    }
                }
            }
            .task(id: revision) { await load() }
            .task(id: movie) {
                audioTracks = []
                if let movie, let tracks = try? await movie.asset.loadTracks(withMediaType: .audio), !Task.isCancelled {
                    audioTracks = tracks
                }
            }
            .task(id: FrameKey(movie: movie, time: sampleTime, scrubbing: scrubbing)) { await sample() }
            .onChange(of: renderKey, initial: true) { _, key in enqueue(key) }
            .background {
                GeometryReader { bounds in
                    Color.clear.ignoresSafeArea().onChange(of: bounds.size, initial: true) { _, size in
                        let width = size.width + bounds.safeAreaInsets.leading + bounds.safeAreaInsets.trailing
                        let height = size.height + bounds.safeAreaInsets.top + bounds.safeAreaInsets.bottom
                        screenRatio = min(width, height) / max(1, width, height)
                    }
                }
            }
            .onDisappear { stop() }
            .alert("编辑未完成", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("知道了", role: .cancel) {}
            } message: { Text(problem ?? "") }
            .alert("确定放弃当前修改吗？", isPresented: $discard) {
                Button("取消", role: .cancel) {}
                Button("放弃", role: .destructive) { dismiss() }
            }
            .alert("添加文字", isPresented: $askingText) {
                TextField("输入文字", text: $entry)
                Button("取消", role: .cancel) {}
                Button("添加") { addText(entry) }
            }
            .confirmationDialog("选择贴纸", isPresented: $stickers) {
                ForEach(["⭐️", "❤️", "🌻", "😎", "🐱", "🎉"], id: \.self) { item in
                    Button(item) { addText(item, sticker: true) }
                }
            }
            .fileImporter(isPresented: $musicPicker, allowedContentTypes: [.audio]) { result in
                do {
                    let url = try result.get()
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    rebuild(music: try EditorFile(copying: url))
                } catch { problem = error.localizedDescription }
            }
            .photosPicker(isPresented: $clipPicker, selection: $clip, matching: .videos)
            .onChange(of: clip) { _, item in
                if let item { rebuild(music: movie?.music, item: item) }
            }
    }

    private var layout: some View {
        VStack(spacing: 0) {
            header.opacity(cropInteracting ? 0 : 1).allowsHitTesting(!cropInteracting)
            if source != nil {
                if compact {
                    HStack(spacing: 0) {
                        canvas
                        ScrollView { controls }.scrollIndicators(.hidden).frame(maxWidth: 355)
                    }
                } else {
                    canvas
                    controls
                }
            } else if initialError {
                Spacer()
                Button("重新加载") { initialError = false; revision += 1 }
                Spacer()
            } else {
                Spacer()
                ProgressView("正在读取原件")
                Spacer()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 9) {
            Button(action: cancel) { icon("xmark").chrome() }.accessibilityLabel("关闭编辑")
            if photo.video { resolution } else { historyButtons }
            Spacer(minLength: 0)
            Button(action: save) {
                Text(videoCopy ? "存为视频" : "保存").font(.system(size: 16, weight: .medium))
                    .foregroundStyle(canSave ? .black : Color(white: 0.74)).frame(minWidth: 62, minHeight: 44)
                    .padding(.horizontal, videoCopy ? 8 : 0).chrome()
            }.disabled(!canSave)
            Menu {
                Button("重置全部更改", systemImage: "arrow.counterclockwise") {
                    stop()
                    history.set(EditSession())
                    restorePosition()
                }.disabled(!changed)
                if photo.live {
                    Button("恢复原封面", systemImage: "livephoto") {
                        change { $0.edit.coverTime = nil }
                        restorePosition()
                    }.disabled(edit.coverTime == nil)
                }
                if movie?.hasSound == true {
                    Menu("原声音量", systemImage: "speaker.wave.2") {
                        ForEach([0, 25, 50, 75, 100], id: \.self) { level in
                            Button("\(level)%") { change { $0.edit.volume = Double(level) / 100 } }
                        }
                    }
                }
                if photo.video {
                    Button("另存为新视频", systemImage: "plus.square.on.square") { save(copy: true) }.disabled(!canSave)
                }
            } label: { icon("ellipsis").rotationEffect(.degrees(90)).chrome() }.accessibilityLabel("更多编辑选项")
        }.padding(.horizontal, 12).frame(height: compact ? 50 : 61)
    }

    private var canSave: Bool { changed && preview != nil && !loadingFrame && !scrubbing && busy == nil }

    private var historyButtons: some View {
        ForEach([false, true], id: \.self) { redo in
            let enabled = redo ? history.canRedo : history.canUndo
            Button {
                stop()
                if redo { history.redo() } else { history.undo() }
                restorePosition()
            } label: {
                icon(redo ? "arrow.uturn.forward" : "arrow.uturn.backward")
                    .foregroundStyle(.black.opacity(enabled ? 1 : 0.23)).chrome(!photo.video)
            }.disabled(!enabled).accessibilityLabel(redo ? "重做" : "撤销")
        }
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 19, weight: .regular)).frame(width: 44, height: 44).contentShape(Rectangle())
    }

    private var resolution: some View {
        let original = max(photo.asset.pixelWidth, photo.asset.pixelHeight)
        let side = edit.maxSide == 0 ? original : edit.maxSide
        let label = side >= 3840 ? "4K" : side >= 2560 ? "2K" : side >= 1920 ? "1080P" : side >= 1280 ? "720P" : "原画"
        return Menu {
            Button("原始分辨率") { binding.maxSide.wrappedValue = 0 }
            ForEach([3840, 2560, 1920, 1280, 854].filter { $0 < original }, id: \.self) { value in
                Button([3840: "4K", 2560: "2K", 1920: "1080P", 1280: "720P", 854: "480P"][value]!) {
                    binding.maxSide.wrappedValue = value
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(edit.maxSide == 854 ? "480P" : label).font(.system(size: 15, weight: .medium))
                Image(systemName: "arrowtriangle.down.fill").font(.system(size: 7)).foregroundStyle(.gray)
            }.frame(width: 88, height: 44).chrome()
        }.accessibilityLabel("视频分辨率")
    }

    private var canvas: some View {
        ZStack {
            if let player {
                MovieSurface(player: player)
                    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime,
                                                                      object: player.currentItem)) { _ in
                        stop()
                        seek(edit.start)
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime,
                                                                      object: player.currentItem)) { _ in
                        stop()
                        problem = "无法播放当前片段。"
                    }
            } else if crop, let preview {
                CropStage(image: preview, edit: binding,
                          liveAspect: photo.live && !videoCopy ? previewEdit.ratio : nil,
                          interacting: $cropInteracting, track: track)
            } else if let image = comparing ? original : preview {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .onTapGesture { if customizingLook { customizingLook = false } }
                    .overlay {
                        if let stroke = currentStroke { InkPreview(mark: stroke) }
                    }
                    .overlay {
                        if panel == .mark || panel == .text {
                            GeometryReader { g in
                                Color.clear.contentShape(Rectangle()).gesture(drawGesture(size: g.size))
                            }
                        }
                    }
            } else { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(photo.video ? Color(white: 0.92) : .clear)
    }

    private var controls: some View {
        VStack(spacing: 0) {
            if photo.video { videoBar }
            else if panel == .live { liveBar }
            if panel == .looks || (!photo.video && panel != .live && !crop) { compareBar }
            Group {
                switch panel {
                case .movie, .live: timeline
                case .crop, .format: CropTools(edit: binding, live: photo.live && !videoCopy, track: track, screenRatio: screenRatio)
                case .adjust: TuningPanel(edit: binding, track: track, enhance: enhance)
                case .looks:
                    PhotoStylePanel(image: frame, response: styleResponse, look: binding.look, expanded: $customizingLook,
                                    small: compact || screenRatio > 0.53, track: track)
                case .mark:
                    MarkTray(tool: $tool, ink: $ink, width: $width) { item in
                        if item == .sticker { stickers = true }
                        else { entry = ""; askingText = true }
                    }.frame(minHeight: 124, alignment: .bottom).padding(.bottom, 6)
                case .text, .music: otherTools
                }
            }.id(panel).transition(.opacity.combined(with: .offset(y: reduced ? 0 : 6)))
            if photo.video && (panel != .movie || trimming) {
                HStack {
                    Button { select(.movie) } label: { icon("chevron.backward") }.accessibilityLabel("返回视频工具")
                    Spacer()
                    Text(panel.rawValue).font(.subheadline.bold())
                    Spacer()
                    Button { select(.movie) } label: { icon("checkmark") }.accessibilityLabel("完成")
                }.padding(.horizontal, 12).frame(height: 56)
            } else {
                ToolStrip(video: photo.video, live: photo.live, panel: panel, select: select)
            }
        }.fixedSize(horizontal: false, vertical: true)
            .opacity(cropInteracting ? 0 : 1).allowsHitTesting(!cropInteracting)
    }

    private var compareBar: some View {
        HStack {
            if panel == .looks {
                if customizingLook {
                    Button { customizingLook = false } label: { icon("chevron.backward") }
                        .accessibilityLabel("返回风格列表")
                }
                Button("还原") { binding.look.wrappedValue = PhotoLook() }
                    .font(.subheadline).frame(minWidth: 44, minHeight: 44)
                    .disabled(edit.look == PhotoLook()).accessibilityLabel("还原风格")
            }
            Spacer()
            icon("rectangle.split.2x1").foregroundStyle(.black.opacity(changed ? 1 : 0.24))
                .gesture(DragGesture(minimumDistance: 0).onChanged { _ in comparing = true }
                    .onEnded { _ in comparing = false })
                .accessibilityLabel("按住对比原图").accessibilityAddTraits(.isButton)
                .accessibilityAction { comparing.toggle() }
        }.overlay {
            if panel == .looks {
                Text(edit.look.preset.rawValue).font(.system(size: 16, weight: .medium))
                    .padding(.horizontal, 13).padding(.vertical, 5).background(.white, in: Capsule())
            }
        }.padding(.horizontal, 12).frame(height: 49)
    }

    private var liveBar: some View {
        HStack {
            playback
            Button(action: mute) { icon(edit.volume == 0 ? "speaker.slash" : "speaker.wave.1") }
                .disabled(movie?.hasSound != true).opacity(movie?.hasSound == true ? 1 : 0.3)
                .accessibilityLabel(edit.volume == 0 ? "恢复声音" : "关闭原声")
            Spacer()
            Menu {
                Button("动态照片") {
                    change { $0.videoCopy = false; $0.edit.start = 0; $0.edit.end = nil }
                    restorePosition()
                }
                Button("另存为视频") { change { $0.videoCopy = true } }
                Button("使用原封面") { change { $0.edit.coverTime = nil }; restorePosition() }
            } label: {
                HStack(spacing: 4) {
                    Text(videoCopy ? "视频副本" : "动态照片").font(.caption)
                    Image(systemName: "chevron.up").font(.system(size: 9))
                }.foregroundStyle(.secondary).padding(.horizontal, 9).frame(height: 27)
                    .background(.black.opacity(0.055), in: Capsule())
            }
        }.padding(.horizontal, 12).frame(height: 46)
    }

    private var videoBar: some View {
        HStack(spacing: 8) {
            playback
            Button {
                stop()
                withAnimation(animation) { trimming.toggle(); panel = .movie }
            } label: { icon(trimming ? "film" : "timeline.selection") }.accessibilityLabel("切换剪辑时间轴")
            Spacer()
            historyButtons
        }.overlay {
            HStack(spacing: 7) {
                Text(clock(max(0, position - edit.start)))
                Divider().frame(height: 10)
                Text(clock((edit.end ?? movie?.duration ?? 0) - edit.start))
            }.font(.system(size: 12, weight: .semibold)).monospacedDigit().padding(.horizontal, 11)
                .frame(height: 29).background(.black.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
        }.padding(.horizontal, 12).frame(height: 55).background(Color(white: 0.92))
    }

    private var playback: some View {
        Button(action: togglePlayback) { icon(player == nil ? "play" : "pause") }
            .accessibilityLabel(player == nil ? "播放" : "暂停")
    }

    private func clock(_ seconds: Double) -> String {
        String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }

    @ViewBuilder private var timeline: some View {
        if let movie {
            VStack(spacing: 6) {
                if photo.live {
                    if videoCopy {
                        Text("剪短后另存为视频，保留原实况").font(.footnote).frame(height: 44)
                    } else {
                        Button {
                            change { $0.edit.coverTime = position }
                            sampleTime = position
                        } label: {
                            Text(edit.coverTime == position ? "已设为封面" : "设为封面")
                                .font(.system(size: 14, weight: .medium)).padding(.horizontal, 17)
                                .frame(height: 41).background(.black.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
                                .overlay(alignment: .bottom) {
                                    Rectangle().fill(Color(white: 0.9)).frame(width: 10, height: 10)
                                        .rotationEffect(.degrees(45)).offset(y: 4)
                                }
                        }.disabled(loadingFrame || player != nil)
                    }
                }
                EditorTimeline(movie: movie, trim: photo.live || trimming, edit: binding, position: position,
                               seek: scrub, finishSeeking: { seek(position) }, track: track,
                               mute: mute, append: { stop(); clipPicker = true })
                    .padding(.horizontal, photo.live || trimming ? 15 : 0)
                if photo.video && trimming {
                    HStack {
                        Text("原声").font(.caption)
                        Slider(value: binding.volume, in: 0...1, onEditingChanged: track).disabled(!movie.hasSound)
                        Text("\(Int(edit.volume * 100))%").font(.caption.monospacedDigit())
                    }.padding(.horizontal)
                }
            }
            .padding(.top, photo.video && !trimming ? 42 : 0)
            .frame(height: photo.live ? 146 : trimming ? 156 : 247, alignment: .top)
        }
    }

    private var otherTools: some View {
        VStack(spacing: 10) {
            switch panel {
            case .music:
                Button(movie?.music == nil ? "选择本地音乐" : "更换音乐") { musicPicker = true }
                if movie?.music != nil {
                    Slider(value: binding.musicVolume, in: 0...1, onEditingChanged: track).accessibilityLabel("音乐音量")
                    Button("移除音乐") { rebuild(music: nil) }
                }
            default:
                HStack(spacing: 14) {
                    EditorCard(title: "添加文字", icon: "textformat") { entry = ""; askingText = true }
                }
                Text("拖动文字可调整位置").font(.footnote).foregroundStyle(.secondary)
            }
        }.padding(.horizontal).frame(height: 136)
    }

    private func select(_ next: EditPanel) {
        stop()
        comparing = false
        customizingLook = false
        withAnimation(animation) {
            trimming = photo.video && next == .movie && panel == .movie && !trimming
            panel = next
        }
        if photo.live && !videoCopy { restorePosition() }
    }

    private func change(_ apply: (inout EditSession) -> Void) {
        stop()
        var next = history.value
        apply(&next)
        history.set(next)
    }

    private func track(_ begin: Bool) {
        tracking = begin
        if begin { history.begin() } else { history.finish() }
    }

    private func restorePosition() {
        let time = photo.live && !videoCopy ? edit.coverTime ?? source?.photoTime ?? 0 : position
        position = min(edit.end ?? movie?.duration ?? 0, max(edit.start, time))
        sampleTime = photo.live && !videoCopy ? edit.coverTime : position
    }

    private func drawGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { drag in
            guard size.width > 0, size.height > 0 else { return }
            let p = CGPoint(x: min(1, max(0, drag.location.x / size.width)),
                            y: min(1, max(0, drag.location.y / size.height)))
            let first = dragBase == nil
            if first {
                track(true)
                dragBase = edit
                moving = edit.marks.lastIndex { ($0.tool == .text || $0.tool == .sticker) && $0.hits(p) }
            }
            guard let initial = dragBase else { return }
            var next = edit
            if panel == .mark && tool == .eraser {
                next.marks.removeAll { $0.hits(p) }
            } else if let moving, let origin = initial.marks[moving].points.first {
                next.marks[moving].points = [CGPoint(x: min(1, max(0, origin.x + drag.translation.width / size.width)),
                                                     y: min(1, max(0, origin.y + drag.translation.height / size.height)))]
            } else if panel == .mark {
                if first {
                    let radius = tool == .mosaic ? max(0.1, width * 5) : tool == .signature ? width * 0.5 : width
                    next.marks.append(EditorMark(tool: tool, points: [p], color: ink, width: radius))
                } else if let last = next.marks.indices.last {
                    if tool == .box { next.marks[last].points = [next.marks[last].points[0], p] }
                    else { next.marks[last].points.append(p) }
                }
            }
            binding.wrappedValue = next
        }.onEnded { _ in
            dragBase = nil
            moving = nil
            track(false)
        }
    }

    private func addText(_ text: String, sticker: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let center = CGPoint(x: 0.5, y: 0.5)
        let mark = EditorMark(tool: sticker ? .sticker : .text, points: [center],
                              color: panel == .mark ? ink : 1, width: sticker ? 0.2 : 0.08,
                              text: String(trimmed.prefix(100)))
        change { $0.edit.marks.append(mark) }
    }

    private func enhance() {
        if edit.autoIntensity > 0 {
            change { $0.edit.setAutomatic(nil) }
            return
        }
        guard let frame, busy == nil else { return }
        stop()
        let baseline = edit
        busy = "正在分析画面"
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                AutomaticCorrection.analyze(frame, baseline: baseline)
            }.value
            busy = nil
            guard let result else {
                problem = "当前画面没有可用的自动调节建议。"
                return
            }
            change { $0.edit.setAutomatic(result) }
        }
    }

    private func cancel() {
        stop()
        if changed { discard = true } else { dismiss() }
    }

    private func mute() {
        if edit.volume > 0 { beforeMute = edit.volume; binding.volume.wrappedValue = 0 }
        else { binding.volume.wrappedValue = beforeMute }
    }

    private func scrub(_ seconds: Double, thumbnail: CGImage?) {
        if !scrubbing { stop(); scrubbing = true }
        position = seconds
        if let thumbnail { frame = CIImage(cgImage: thumbnail) }
    }

    private func seek(_ seconds: Double) {
        stop()
        scrubbing = false
        position = seconds
        sampleTime = seconds
    }

    private func togglePlayback() {
        if player != nil {
            let seconds = position
            seek(seconds)
            return
        }
        guard let movie else { return }
        let item = AVPlayerItem(asset: movie.asset)
        let settings = previewEdit
        item.videoComposition = settings.composition(for: movie.asset)
        item.audioMix = settings.audioMix(for: audioTracks)
        let end = edit.end ?? movie.duration
        item.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 600)
        let av = AVPlayer(playerItem: item)
        let start = position >= end - 0.05 || photo.live ? edit.start : max(edit.start, position)
        av.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        do { try GalleryAudio.activate(audioID) }
        catch { problem = "无法启用声音，请检查音频输出。"; return }
        av.volume = 1
        av.isMuted = false
        player = av
        observer = av.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak av] time in
            guard let av, player === av, time.seconds.isFinite else { return }
            position = min(end, max(edit.start, time.seconds))
        }
        av.play()
    }

    private func stop() {
        if let observer { player?.removeTimeObserver(observer) }
        observer = nil
        player?.pause()
        player = nil
        GalleryAudio.release(audioID)
    }

    private func rebuild(music: EditorFile?, item: PhotosPickerItem? = nil) {
        guard let movie, let original = source?.movie else { return }
        stop()
        busy = item == nil ? "正在更新音乐" : "正在拼接视频"
        Task {
            defer { busy = nil; clip = nil }
            do {
                let file = try await item?.loadTransferable(type: EditorFile.self)
                if item != nil && file == nil { throw EditError("无法读取选择的视频。") }
                let next = try await movie.changing(original: original, append: file, music: music)
                change {
                    $0.project = next
                    if file != nil { $0.edit.end = nil }
                    if music == nil { $0.edit.musicVolume = 0.45 }
                }
                seek(item == nil ? position : movie.duration)
            } catch { problem = error.localizedDescription }
        }
    }

    private func load() async {
        do {
            let input = try await EditSource(photo: photo)
            try Task.checkCancellation()
            let first = try await input.frame(at: photo.video ? 0 : nil, small: true)
            try Task.checkCancellation()
            let response = await Task.detached(priority: .userInitiated) {
                StyleStatistics.analyze(first, context: EditSource.context)?.response
            }.value
            try Task.checkCancellation()
            styleResponse = response
            frame = first
            position = min(input.duration, max(0, input.photoTime))
            if let asset = input.movie {
                base = MovieProject(asset: asset, duration: input.duration, hasSound: input.hasSound)
            }
            source = input
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription; initialError = true }
        }
    }

    private struct FrameKey: Equatable {
        let movie: MovieProject?
        let time: Double?
        let scrubbing: Bool
    }

    private func sample() async {
        guard !scrubbing, let movie, let source else { return }
        loadingFrame = true
        defer { if !Task.isCancelled { loadingFrame = false } }
        do {
            try await Task.sleep(for: .milliseconds(28))
            let next: CIImage
            if photo.live && sampleTime == nil { next = try await source.frame(at: nil, small: true) }
            else { next = try await movie.frame(at: sampleTime ?? position) }
            try Task.checkCancellation()
            frame = next
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    private struct RenderKey: Equatable {
        let frame: CIImage
        let edit: MediaAdjustments
        let interactive: Bool
    }

    private var currentStroke: EditorMark? {
        guard panel == .mark, let start = dragBase, edit.marks.count > start.marks.count,
              let stroke = edit.marks.last, [.pen, .signature, .box].contains(stroke.tool) else { return nil }
        return stroke
    }

    private var renderKey: RenderKey? {
        guard let frame else { return nil }
        var settings = previewEdit
        if currentStroke != nil { settings.marks.removeLast() }
        if crop {
            // CropStage moves a mask over this uncropped image, keeping all
            // original pixels available while the user drags the corners.
            settings.zoom = 1
            settings.horizontal = 0.5
            settings.vertical = 0.5
            settings.ratio = 0
            settings.cropPreset = "自由"
        }
        return RenderKey(frame: frame, edit: settings, interactive: tracking && !cropInteracting)
    }

    // Publish completed frames even during a continuous gesture. At most one
    // frame is being rendered, and only the latest pending request is retained.
    private func enqueue(_ key: RenderKey?) {
        pendingRender = key
        guard !rendering, key != nil else { return }
        rendering = true
        Task {
            defer { rendering = false }
            while let request = pendingRender {
                pendingRender = nil
                let input = request.frame
                let needsOriginal = input != originalFrame
                let pair = await Task.detached(priority: .userInitiated) {
                    let scale = request.interactive ? min(1, 780 / max(input.extent.width, input.extent.height)) : 1
                    let previewInput = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                    let adjusted = request.edit.render(previewInput)
                    let context = EditSource.context
                    return (context.createCGImage(adjusted, from: adjusted.extent),
                            needsOriginal ? context.createCGImage(input, from: input.extent) : nil)
                }.value
                preview = pair.0
                if needsOriginal { original = pair.1; originalFrame = input }
                if preview == nil && pendingRender == nil { problem = "无法渲染预览，请重置后重试。" }
            }
        }
    }

    private func save() { save(copy: videoCopy) }
    private func save(copy: Bool) {
        guard let source, canSave else { return }
        stop()
        busy = copy ? "正在另存视频" : "正在保存到系统图库"
        let value = previewEdit
        Task {
            do {
                try await source.save(value, photo: photo, project: movie, asVideo: copy)
                await library.refresh()
                dismiss()
            } catch {
                problem = error.localizedDescription
                busy = nil
            }
        }
    }
}

private extension View {
    func chrome(_ visible: Bool = true) -> some View {
        background(.white.opacity(visible ? 0.74 : 0), in: Capsule())
            .shadow(color: .black.opacity(visible ? 0.09 : 0), radius: 9, y: 1)
    }
}

// Keep the image transform separate from the edit. Resizing the selection
// must not implicitly zoom the image when a handle is released.
private struct CropStage: View {
    let image: CGImage
    @Binding var edit: MediaAdjustments
    let liveAspect: Double?
    @Binding var interacting: Bool
    let track: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var initial: MediaAdjustments?
    @State private var draft: MediaAdjustments?
    @GestureState private var dragging = false
    @GestureState private var magnifying = false
    @State private var pinching = false
    @State private var corner: CGPoint?
    @State private var placements = [Placement]()

    private struct Placement {
        let crop: CGRect
        let bounds: CGRect
        let focus: CGRect
    }

    private func remember(_ value: MediaAdjustments) {
        let placement = Placement(crop: selection(value), bounds: bounds, focus: focus(for: value))
        placements.append(placement)
        if placements.count > 60 { placements.removeFirst() }
    }

    private func focus(for value: MediaAdjustments) -> CGRect {
        let original = initial ?? edit
        let before = selection(original)
        let reference = placements.last { $0.crop == before && $0.bounds == bounds }?.focus ?? before
        // A handle moves over the stationary source. Pan and pinch do the
        // opposite, preserving the frame's on-screen size and position.
        guard corner == nil else { return reference }
        let after = selection(value)
        let scale = after.width / before.width
        return CGRect(x: after.minX + (reference.minX - before.minX) * scale,
                      y: after.minY + (reference.minY - before.minY) * scale,
                      width: reference.width * scale, height: reference.height * scale)
    }

    private var bounds: CGRect {
        CGRect(x: 0, y: 0, width: image.width, height: image.height)
    }

    private func selection(_ value: MediaAdjustments) -> CGRect {
        var settings = value
        if let liveAspect { settings.ratio = liveAspect }
        let rect = settings.cropRect(bounds)
        return CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    var body: some View {
        GeometryReader { g in
            let area = CGRect(origin: .zero, size: g.size).insetBy(dx: 23, dy: 22)
            let crop = selection(draft ?? edit)
            let focus = focus(for: draft ?? edit)
            let scale = max(0.001, min(area.width / focus.width, area.height / focus.height))
            let x = area.midX - focus.midX * scale
            let y = area.midY - focus.midY * scale
            let frame = CGRect(x: x + crop.minX * scale, y: y + crop.minY * scale,
                               width: crop.width * scale, height: crop.height * scale)
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1).resizable()
                    .frame(width: bounds.width * scale, height: bounds.height * scale)
                    .offset(x: x, y: y)
                Color(white: 0.95).opacity(interacting ? 0.46 : 0.76)
                    .mask {
                        Rectangle().overlay(alignment: .topLeading) {
                            Rectangle().frame(width: frame.width, height: frame.height)
                                .offset(x: frame.minX, y: frame.minY).blendMode(.destinationOut)
                        }.compositingGroup()
                    }
                CropBorder(active: interacting)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
            .clipped().contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { drag in
                    guard !pinching else { return }
                    if initial == nil {
                        let point = drag.startLocation
                        guard frame.insetBy(dx: -22, dy: -22).contains(point) else { return }
                        let nearX = min(abs(point.x - frame.minX), abs(point.x - frame.maxX))
                        let nearY = min(abs(point.y - frame.minY), abs(point.y - frame.maxY))
                        let free = liveAspect == nil && edit.cropPreset == "自由"
                        if (nearX <= 28 && nearY <= 28) || (free && min(nearX, nearY) <= 16) {
                            corner = CGPoint(x: nearX > 28 ? 0.5 : point.x < frame.midX ? 0 : 1,
                                             y: nearY > 28 ? 0.5 : point.y < frame.midY ? 0 : 1)
                        }
                        begin()
                    }
                    guard let start = initial else { return }
                    let old = selection(start)
                    let dx = drag.translation.width / scale
                    let dy = drag.translation.height / scale
                    var next = start
                    if let corner {
                        let u = corner.x == 0.5 ? 0 : dx / old.width * (corner.x == 0 ? 1 : -1)
                        let v = corner.y == 0.5 ? 0 : dy / old.height * (corner.y == 0 ? 1 : -1)
                        let locked = liveAspect ?? (start.cropPreset == "自由" ? nil : start.ratio)
                        next.resizeCorner(in: bounds, left: corner.x == 0, top: corner.y == 0,
                                          dx: u, dy: v, initial: start, lockedRatio: locked)
                        if liveAspect != nil { next.ratio = start.ratio }
                    } else {
                        let maxX = bounds.width - old.width
                        let maxY = bounds.height - old.height
                        if maxX > 0.01 { next.horizontal = min(1, max(0, start.horizontal - dx / maxX)) }
                        if maxY > 0.01 { next.vertical = min(1, max(0, start.vertical - dy / maxY)) }
                    }
                    draft = next
                }.onEnded { _ in if !pinching { finish() } })
            .simultaneousGesture(MagnifyGesture().updating($magnifying) { _, active, _ in active = true }
                .onChanged { gesture in
                    if !pinching {
                        pinching = true
                        begin()
                        if let draft {
                            remember(draft)
                            initial = draft
                        }
                        corner = nil
                    }
                    guard var next = initial else { return }
                    let point = gesture.startLocation
                    let anchor = CGPoint(x: (point.x - frame.minX) / frame.width,
                                         y: (point.y - frame.minY) / frame.height)
                    next.magnifyCrop(in: bounds, by: gesture.magnification, anchor: anchor, liveAspect: liveAspect)
                    draft = next
                }.onEnded { _ in finish() })
            .onChange(of: dragging || magnifying) { _, active in
                if !active { finish() }
            }
            .onDisappear { finish() }
        }
    }
    private func begin() {
        guard initial == nil else { return }
        track(true)
        initial = edit
        interacting = true
    }
    private func finish() {
        guard initial != nil else { return }
        // Commit only once. Gesture updates redraw the mask locally without
        // rebuilding the editor, updating its history or rendering the image.
        if let draft {
            remember(draft)
            edit = draft
        }
        draft = nil
        pinching = false
        track(false)
        initial = nil
        corner = nil
        withAnimation(reduced ? nil : .easeOut(duration: 0.16)) { interacting = false }
    }
}

private struct InkPreview: View {
    let mark: EditorMark
    var body: some View {
        Canvas { context, size in
            let points = mark.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
            guard let first = points.first, let last = points.last else { return }
            var path = Path()
            if mark.tool == .box {
                path.addRect(CGRect(x: first.x, y: first.y, width: last.x - first.x, height: last.y - first.y).standardized)
            } else {
                path.move(to: first)
                path.addLines(points)
            }
            let style = StrokeStyle(lineWidth: mark.width * min(size.width, size.height), lineCap: .round, lineJoin: .round)
            context.stroke(path, with: .color(Color(cgColor: EditorMark.inks[mark.color])), style: style)
        }.allowsHitTesting(false)
    }
}

private struct CropBorder: View {
    let active: Bool
    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            context.stroke(Path(bounds), with: .color(.white), lineWidth: 2)
            context.stroke(Path(bounds), with: .color(.black.opacity(0.55)), lineWidth: 0.8)
            for x in [0.0, size.width] {
                for y in [0.0, size.height] {
                    var path = Path()
                    path.move(to: CGPoint(x: x + (x == 0 ? 14 : -14), y: y))
                    path.addLine(to: CGPoint(x: x, y: y))
                    path.addLine(to: CGPoint(x: x, y: y + (y == 0 ? 14 : -14)))
                    context.stroke(path, with: .color(.black), lineWidth: 3)
                }
            }
            if active {
                for f in [1.0 / 3, 2.0 / 3] {
                    var path = Path()
                    path.move(to: CGPoint(x: size.width * f, y: 0))
                    path.addLine(to: CGPoint(x: size.width * f, y: size.height))
                    path.move(to: CGPoint(x: 0, y: size.height * f))
                    path.addLine(to: CGPoint(x: size.width, y: size.height * f))
                    context.stroke(path, with: .color(.white.opacity(0.7)), lineWidth: 0.8)
                }
            }
        }.allowsHitTesting(false)
    }
}
#endif
