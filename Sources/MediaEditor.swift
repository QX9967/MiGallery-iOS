#if os(iOS)
import SwiftUI
import AVFoundation
import CoreImage

private enum EditPanel: String, CaseIterable {
    case style = "风格", adjust = "调整", crop = "裁剪", movie = "视频", live = "实况"
    var icon: String {
        switch self {
        case .style: return "camera.filters"
        case .adjust: return "slider.horizontal.3"
        case .crop: return "crop"
        case .movie: return "film"
        case .live: return "livephoto"
        }
    }
}

private struct StyleSample: View {
    let image: CIImage?
    let style: ToneStyle
    @State private var thumbnail: CGImage?
    var body: some View {
        Color.gray.opacity(0.16).overlay {
            if let thumbnail { Image(decorative: thumbnail, scale: 1).resizable().scaledToFill() }
        }.clipped().task(id: image) {
            guard let image else { return }
            var value = MediaAdjustments()
            value.style = style
            value.ratio = 1
            let adjusted = value.render(image, outputSize: CGSize(width: 150, height: 150))
            let cg = await Task.detached { EditSource.context.createCGImage(adjusted, from: adjusted.extent) }.value
            if !Task.isCancelled { thumbnail = cg }
        }
    }
}

struct MediaEditor: View {
    let photo: Photo
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSize
    @State private var panel = EditPanel.adjust
    @State private var source: EditSource?
    @State private var edit = MediaAdjustments()
    @State private var position = 0.0
    @State private var frame: CIImage?
    @State private var preview: CGImage?
    @State private var player: AVPlayer?
    @State private var saving = false
    @State private var problem: String?
    @State private var initialError = false
    @State private var revision = 0
    @State private var loadingFrame = false
    @State private var beforeMute = 1.0

    private var panels: [EditPanel] {
        [.style, .adjust, .crop] + (photo.live ? [.live] : photo.video ? [.movie] : [])
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("取消") { stop(); dismiss() }.frame(minWidth: 52, minHeight: 44)
                Spacer()
                Button("重置") { stop(); edit = MediaAdjustments(); position = 0 }
                    .disabled(edit == MediaAdjustments())
                Spacer()
                Button("保存", action: save).buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .disabled(edit == MediaAdjustments() || preview == nil || loadingFrame)
            }.padding(.horizontal, 14).frame(height: 54)
            if let source {
                if verticalSize == .compact {
                    HStack { canvas; controls(source).frame(maxWidth: 345) }
                } else {
                    canvas
                    controls(source).frame(height: 275)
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
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .edgeBack(enabled: !saving) { stop(); dismiss() }
        .overlay {
            if saving {
                ZStack {
                    Color.black.opacity(0.58).ignoresSafeArea()
                    ProgressView("正在保存到系统图库").padding(22)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                }
            }
        }
        .task(id: revision) {
            do {
                let input = try await EditSource(photo: photo)
                try Task.checkCancellation()
                frame = try await input.frame(at: photo.video ? 0 : nil, small: true)
                source = input
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription; initialError = true }
            }
        }
        .task(id: photo.live ? edit.coverTime : position) {
            guard let source, source.movie != nil else { return }
            loadingFrame = true
            do {
                try await Task.sleep(for: .milliseconds(45))
                let image = try await source.frame(at: photo.live ? edit.coverTime : position, small: true)
                try Task.checkCancellation()
                frame = image
                loadingFrame = false
            } catch {
                if !Task.isCancelled {
                    loadingFrame = false
                    if photo.live { edit.coverTime = nil }
                    problem = error.localizedDescription
                }
            }
        }
        .task(id: RenderKey(frame: frame, edit: edit)) {
            guard let frame else { return }
            let value = edit
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            let result = await Task.detached(priority: .userInitiated) {
                let rendered = value.render(frame)
                return EditSource.context.createCGImage(rendered, from: rendered.extent)
            }.value
            if !Task.isCancelled {
                preview = result
                if result == nil { problem = "无法渲染预览，请重置后重试。" }
            }
        }
        .onDisappear { stop() }
        .alert("编辑未完成", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: { Text(problem ?? "") }
    }

    private struct RenderKey: Equatable {
        let frame: CIImage?
        let edit: MediaAdjustments
    }

    private var canvas: some View {
        ZStack {
            if let player {
                MovieSurface(player: player)
                    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime,
                                                                      object: player.currentItem)) { _ in stop() }
                    .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime,
                                                                      object: player.currentItem)) { _ in
                        stop()
                        problem = "无法播放当前片段。"
                    }
            } else if let preview {
                Image(decorative: preview, scale: 1)
                    .resizable().scaledToFit()
                    .overlay {
                        if panel == .crop {
                            GeometryReader { g in
                                Path { path in
                                    for fraction in [1.0 / 3, 2.0 / 3] {
                                        let x = g.size.width * fraction
                                        let y = g.size.height * fraction
                                        path.move(to: CGPoint(x: x, y: 0))
                                        path.addLine(to: CGPoint(x: x, y: g.size.height))
                                        path.move(to: CGPoint(x: 0, y: y))
                                        path.addLine(to: CGPoint(x: g.size.width, y: y))
                                    }
                                }.stroke(.white.opacity(0.55), lineWidth: 0.5)
                            }.border(.white.opacity(0.85), width: 1)
                        }
                    }
            } else { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomTrailing) {
            if let source, source.movie != nil {
                Button { togglePlayback(source) } label: {
                    Image(systemName: player == nil ? "play.fill" : "pause.fill")
                        .frame(width: 46, height: 46).background(.thinMaterial, in: Circle())
                }.buttonStyle(.plain).padding(12).accessibilityLabel(player == nil ? "播放编辑效果" : "停止预览")
            }
        }.padding(.vertical, 6)
    }

    private func controls(_ source: EditSource) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 4) {
                    switch panel {
                    case .style:
                        HStack(spacing: 4) {
                            ForEach(ToneStyle.allCases, id: \.self) { style in
                                Button {
                                    edit.style = style
                                    if style == .original { edit.strength = 0.8 }
                                } label: {
                                    VStack(spacing: 6) {
                                        StyleSample(image: frame, style: style)
                                            .frame(height: 65).clipShape(RoundedRectangle(cornerRadius: 9))
                                            .overlay(RoundedRectangle(cornerRadius: 9)
                                                .strokeBorder(edit.style == style ? Color.blue : .clear, lineWidth: 2))
                                        Text(style.rawValue).lineLimit(1).minimumScaleFactor(0.7).font(.caption)
                                    }.frame(maxWidth: .infinity)
                                }.buttonStyle(.plain)
                            }
                        }
                        slider("强度", $edit.strength, 0...1).disabled(edit.style == .original)
                        note("本地调色预设，效果与苹果摄影风格有差异。")
                    case .adjust:
                        slider("亮度", $edit.brightness, -0.5...0.5)
                        slider("对比度", $edit.contrast, 0.5...1.5)
                        slider("饱和度", $edit.saturation, 0...2)
                        if !photo.video && !photo.live { note("保存为标准动态范围照片，可在系统照片中还原原片。") }
                    case .crop:
                        if !photo.live {
                            Picker("画幅", selection: $edit.ratio) {
                                Text("原比例").tag(0.0)
                                Text("1:1").tag(1.0)
                                Text("4:5").tag(0.8)
                                Text("16:9").tag(16.0 / 9)
                                Text("9:16").tag(9.0 / 16)
                            }.pickerStyle(.segmented).padding(.bottom, 4)
                        } else { note("实况保留原比例，静态封面和动态画面会一起裁剪。") }
                        slider("放大", $edit.zoom, 1...4)
                        let size = frame?.extent ?? .zero
                        let cropped = edit.cropRect(size)
                        slider("左右", $edit.horizontal, 0...1).disabled(cropped.width >= size.width - 0.01)
                        slider("上下", $edit.vertical, 0...1).disabled(cropped.height >= size.height - 0.01)
                    case .movie:
                        let limit = min(0.1, source.duration / 3)
                        let end = edit.end ?? source.duration
                        slider("预览", $position, edit.start...end, seconds: true)
                        slider("起点", Binding(get: { edit.start }, set: { edit.start = $0; position = $0 }),
                               0...max(0.000001, end - limit), seconds: true)
                        slider("终点", Binding(get: { end }, set: { edit.end = $0; position = $0 }),
                               min(edit.start + limit, source.duration - 0.000001)...source.duration, seconds: true)
                        sound(source)
                    case .live:
                        slider("封面", Binding(get: { edit.coverTime ?? min(source.photoTime, source.duration) },
                                             set: { edit.coverTime = $0 }), 0...source.duration, seconds: true)
                        Button("使用原封面") { edit.coverTime = nil }.disabled(edit.coverTime == nil)
                            .font(.subheadline).frame(minHeight: 32)
                        sound(source)
                        note("视频帧可能比原封面模糊。更换封面不会改变实况拍摄时间点。")
                    }
                }.padding(.horizontal, 20).padding(.vertical, 10)
            }.scrollBounceBehavior(.basedOnSize)
            Divider()
            HStack(spacing: 0) {
                ForEach(panels, id: \.self) { tab in
                    Button { stop(); panel = tab } label: {
                        VStack(spacing: 5) {
                            Image(systemName: tab.icon).font(.system(size: 19))
                            Text(tab.rawValue).font(.caption)
                        }.frame(maxWidth: .infinity, minHeight: 60).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(panel == tab ? Color.accentColor : .secondary)
                }
            }
        }
        .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal, 8)
        .onChange(of: edit) { _, _ in stop() }
        .onChange(of: position) { _, _ in stop() }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func slider(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, seconds: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(name).frame(width: 46, alignment: .leading)
            Slider(value: value, in: range).accessibilityLabel(name)
            Text(String(format: seconds ? "%.2fs" : "%.0f%%", value.wrappedValue * (seconds ? 1 : 100)))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
                .frame(width: seconds ? 74 : 48, alignment: .trailing)
        }.font(.subheadline).frame(minHeight: 40)
    }

    @ViewBuilder private func sound(_ source: EditSource) -> some View {
        if source.hasSound {
            HStack {
                slider("音量", $edit.volume, 0...1)
                Button {
                    if edit.volume > 0 { beforeMute = edit.volume; edit.volume = 0 }
                    else { edit.volume = beforeMute }
                } label: {
                    Image(systemName: edit.volume == 0 ? "speaker.slash" : "speaker.wave.2")
                        .frame(width: 38, height: 40)
                }.accessibilityLabel(edit.volume == 0 ? "恢复声音" : "静音")
            }
        } else { note("原件没有音轨") }
    }

    private func togglePlayback(_ source: EditSource) {
        if player != nil { stop(); return }
        guard let asset = source.movie else { return }
        let item = AVPlayerItem(asset: asset)
        item.videoComposition = edit.composition(for: asset)
        item.forwardPlaybackEndTime = CMTime(seconds: edit.end ?? source.duration, preferredTimescale: 600)
        let movie = AVPlayer(playerItem: item)
        movie.volume = Float(edit.volume)
        movie.seek(to: CMTime(seconds: edit.start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        player = movie
        movie.play()
    }

    private func stop() {
        player?.pause()
        player = nil
    }

    private func save() {
        guard let source, !saving else { return }
        stop()
        saving = true
        Task {
            do {
                try await source.save(edit, photo: photo)
                await library.refresh()
                dismiss()
            } catch {
                problem = error.localizedDescription
                saving = false
            }
        }
    }
}
#endif
