#if os(iOS)
import SwiftUI
import AVFoundation

struct EditorTimeline: View {
    let movie: MovieProject
    let trim: Bool
    @Binding var edit: MediaAdjustments
    let position: Double
    let seek: (Double, CGImage?) -> Void
    let finishSeeking: () -> Void
    let track: (Bool) -> Void
    let mute: () -> Void
    let append: () -> Void
    @State private var images = [CGImage]()
    @State private var origin: Double?
    @State private var handle = 0

    private var duration: Double { movie.duration }
    private var end: Double { edit.end ?? duration }
    private var minLength: Double { min(duration / 3, 0.12) }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            if trim {
                let span = max(1, w - 32)
                let left = span * edit.start / duration
                let right = 32 + span * end / duration
                ZStack(alignment: .leading) {
                    strip(width: w)
                    Rectangle().fill(.black.opacity(0.5)).frame(width: left, height: 58)
                    Rectangle().fill(.black.opacity(0.5)).frame(width: max(0, w - right), height: 58).offset(x: right)
                    RoundedRectangle(cornerRadius: 9).strokeBorder(.orange, lineWidth: 2)
                        .frame(width: right - left, height: 58).offset(x: left)
                    grip.offset(x: left)
                    grip.offset(x: right - 16)
                    Text(String(format: "%.1fs", end - edit.start)).font(.caption2).foregroundStyle(.white)
                        .shadow(radius: 2).offset(x: left + 20, y: 18)
                    cursor.offset(x: 14 + span * position / duration)
                }.frame(height: 58).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        if origin == nil {
                            let x = value.startLocation.x
                            handle = abs(x - left - 8) < 16 ? -1 : abs(x - right + 8) < 16 ? 1 : 0
                            origin = handle < 0 ? edit.start : end
                            if handle != 0 { track(true) }
                        }
                        let next = (origin ?? 0) + value.translation.width / span * duration
                        if handle < 0 {
                            let time = min(end - minLength, max(0, next))
                            edit.start = time
                            scrub(time)
                        } else if handle > 0 {
                            let time = min(duration, max(edit.start + minLength, next))
                            edit.end = time >= duration ? nil : time
                            scrub(time)
                        } else {
                            scrub(min(end, max(edit.start, (value.location.x - 16) / span * duration)))
                        }
                    }.onEnded { _ in finish() })
                    .frame(height: g.size.height)
            } else {
                let length = max(w * 0.82, min(w * 5, duration * 24))
                let startX = w / 2 - length * (position - edit.start) / max(0.01, end - edit.start)
                ZStack(alignment: .leading) {
                    Color.clear.contentShape(Rectangle())
                    strip(width: length)
                        .clipShape(RoundedRectangle(cornerRadius: 8)).offset(x: startX)
                    cursor.offset(x: w / 2 - 1.5)
                    Button(action: mute) {
                        VStack(spacing: 4) {
                            Image(systemName: edit.volume == 0 ? "speaker.slash" : "speaker.wave.1")
                            Text(!movie.hasSound ? "无原声" : edit.volume == 0 ? "开启原声" : "关闭原声").font(.system(size: 10))
                        }.frame(width: 76, height: 58)
                    }.disabled(!movie.hasSound).offset(x: startX - 95)
                    Button(action: append) {
                        Image(systemName: "plus").font(.system(size: 21, weight: .medium))
                            .frame(width: 34, height: 34).background(.white, in: RoundedRectangle(cornerRadius: 9))
                            .frame(width: 46, height: 46)
                    }.offset(x: w - 53).accessibilityLabel("追加视频")
                }.frame(width: w, height: g.size.height).contentShape(Rectangle()).clipped()
                    .simultaneousGesture(DragGesture(minimumDistance: 5, coordinateSpace: .global).onChanged { drag in
                        if origin == nil { origin = position }
                        scrub(min(end, max(edit.start, (origin ?? 0) - drag.translation.width / length * (end - edit.start))))
                    }.onEnded { _ in finish() })
            }
        }.frame(height: 82)
        .onDisappear { finish() }
        .task(id: ObjectIdentifier(movie)) {
            images = []
            let count = min(36, max(10, Int(duration * 1.3)))
            let generator = AVAssetImageGenerator(asset: movie.asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 192, height: 192)
            var frames = [CGImage]()
            for i in 0..<count {
                if Task.isCancelled { return }
                let time = CMTime(seconds: duration * (Double(i) + 0.5) / Double(count), preferredTimescale: 600)
                if let sample = try? await generator.image(at: time), !Task.isCancelled {
                    frames.append(sample.image)
                    if frames.count == 1 { images = frames }
                }
            }
            if !Task.isCancelled { images = frames }
        }
    }

    private func scrub(_ time: Double) {
        let index = min(images.count - 1, Int(time / duration * Double(images.count)))
        seek(time, index >= 0 ? images[index] : nil)
    }

    private func finish() {
        if origin != nil { finishSeeking() }
        if handle != 0 { track(false) }
        origin = nil
        handle = 0
    }

    private var cursor: some View {
        Capsule().fill(.black).frame(width: 3, height: trim ? 72 : 82)
            .shadow(color: .white.opacity(0.8), radius: 1)
    }
    private var grip: some View {
        RoundedRectangle(cornerRadius: 6).fill(.orange).frame(width: 16, height: 58)
            .overlay(Capsule().frame(width: 2, height: 17))
    }
    private func strip(width: CGFloat) -> some View {
        Canvas { context, size in
            guard !images.isEmpty else { return }
            let samples = trim ? images.count : max(1, Int(ceil(size.width / 48)))
            let step = size.width / CGFloat(samples)
            for i in 0..<samples {
                let time = edit.start + (Double(i) + 0.5) / Double(samples) * (end - edit.start)
                let index = trim ? i : min(images.count - 1, Int(time / duration * Double(images.count)))
                let cg = images[index]
                let x = CGFloat(i) * step
                var tile = context
                tile.clip(to: Path(CGRect(x: x, y: 0, width: step + 0.5, height: size.height)))
                let scale = max(step / CGFloat(cg.width), size.height / CGFloat(cg.height))
                let w = CGFloat(cg.width) * scale, h = CGFloat(cg.height) * scale
                tile.draw(Image(decorative: cg, scale: 1), in: CGRect(x: x + (step - w) / 2,
                                                                    y: (size.height - h) / 2, width: w, height: h))
            }
        }.frame(width: width, height: 58).background(.black.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
#endif
