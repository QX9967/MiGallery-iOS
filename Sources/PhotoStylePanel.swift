#if os(iOS)
import SwiftUI
import CoreImage

struct PhotoStylePanel: View {
    let image: CIImage?
    let response: StyleResponse?
    @Binding var look: PhotoLook
    @Binding var expanded: Bool
    let small: Bool
    let track: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var offset: CGFloat = 0
    @GestureState private var sliding = false
    private let presets = PhotoLook.Preset.allCases
    private var index: Int { presets.firstIndex(of: look.preset) ?? 0 }
    private var animation: Animation? { reduced ? nil : .snappy(duration: 0.22) }

    var body: some View {
        Group {
            if expanded {
                VStack(spacing: 2) {
                    HStack(spacing: 0) {
                        readout("色调", "sun.max", $look.tone)
                        StylePad(look: $look, track: track)
                            .frame(width: small ? 136 : 178, height: small ? 136 : 178)
                        readout(look.preset.monochrome ? "对比度" : "颜色", "paintpalette", $look.color)
                    }
                    HStack(spacing: 12) {
                        Text("强度")
                        Slider(value: Binding(get: { Double(look.intensity) },
                                              set: { look.intensity = Int($0) }),
                               in: 0...100, step: 1, onEditingChanged: track)
                            .accessibilityLabel("风格强度")
                        Text("\(look.intensity)").monospacedDigit().frame(width: 32)
                    }.font(.subheadline).padding(.horizontal, 26).frame(height: 48)
                }
            } else {
                carousel
            }
        }.animation(animation, value: expanded)
    }

    private func readout(_ name: String, _ symbol: String, _ value: Binding<Int>) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 18))
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value.wrappedValue > 0 ? "+\(value.wrappedValue)" : String(value.wrappedValue)).font(.headline.monospacedDigit())
        }.frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore).accessibilityLabel(name)
            .accessibilityValue(String(value.wrappedValue))
            .accessibilityAdjustableAction { direction in
                let delta = direction == .increment ? 5 : -5
                value.wrappedValue = min(100, max(-100, value.wrappedValue + delta))
            }
    }

    private func choose(_ next: Int) {
        withAnimation(animation) {
            offset = 0
            if presets.indices.contains(next), next != index { look = PhotoLook(preset: presets[next]) }
        }
    }

    private var carousel: some View {
        VStack(spacing: 6) {
            Circle().frame(width: 5, height: 5)
            GeometryReader { g in
                let side = min(60, g.size.width * 0.15)
                let pitch = side + 6
                let progress = offset / (pitch + 18)
                ZStack {
                    ForEach(presets.indices, id: \.self) { i in
                        let distance = i - index
                        let position = CGFloat(distance) + progress
                        let gap = 18 * min(1, max(-1, position))
                        Button {
                            guard !sliding else { return }
                            if distance == 0 { expanded = true } else { choose(i) }
                        } label: {
                            StyleSample(image: image, response: response, preset: presets[i])
                                .opacity(distance == 0 ? 0 : 1)
                                .frame(width: side, height: side)
                                .overlay {
                                    if distance == 0 { DotGrid(look: look, mini: true) }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .accessibilityLabel(distance == 0 ? "自定义风格" : presets[i].rawValue)
                        .accessibilityHidden(abs(distance) > 2)
                        .offset(x: position * pitch + gap)
                    }
                    ForEach([-1, 1], id: \.self) { sign in
                        Capsule().fill(.black.opacity(0.13)).frame(width: 3, height: side * 0.64)
                            .offset(x: CGFloat(sign) * (side / 2 + 12))
                            .opacity(max(0, 1 - abs(progress) * 5)).allowsHitTesting(false)
                    }
                }
                .frame(width: g.size.width, height: g.size.height)
                .mask(LinearGradient(stops: [
                    .init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                    .init(color: .black, location: 0.88), .init(color: .clear, location: 1)
                ], startPoint: .leading, endPoint: .trailing))
                .clipped().contentShape(Rectangle())
                .highPriorityGesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
                    .updating($sliding) { _, active, _ in active = true }
                    .onChanged { event in
                        let dx = event.translation.width
                        guard abs(dx) > abs(event.translation.height) else { return }
                        let edge = dx > 0 ? index == 0 : index == presets.count - 1
                        let travel = pitch + 18
                        offset = edge ? min(18, max(-18, dx * 0.24)) : min(travel, max(-travel, dx))
                    }
                    .onEnded { event in
                        let dx = event.translation.width
                        let advance = abs(dx) > 16 && abs(dx) > abs(event.translation.height)
                        choose(index + (advance ? (dx < 0 ? 1 : -1) : 0))
                    })
                .onChange(of: sliding) { _, active in
                    if !active && offset != 0 { withAnimation(animation) { offset = 0 } }
                }
            }.frame(height: 66)
            Button("自定义") { expanded = true }
                .font(.subheadline).frame(minWidth: 80, minHeight: 40)
        }.padding(.vertical, 4)
    }
}

private struct StylePad: View {
    @Binding var look: PhotoLook
    let track: (Bool) -> Void
    @State private var dragging = false
    @GestureState private var touching = false

    var body: some View {
        GeometryReader { g in
            let size = g.size.width
            let margin = size * DotGrid.inset
            let span = max(1, size - 2 * margin)
            DotGrid(look: look, mini: false)
                .clipShape(RoundedRectangle(cornerRadius: 24))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($touching) { _, down, _ in down = true }
                    .onChanged { event in
                        if !dragging { dragging = true; track(true) }
                        var next = look
                        next.move(to: CGPoint(x: (event.location.x - margin) / span,
                                              y: (event.location.y - margin) / span))
                        if next != look { look = next }
                    }
                    .onEnded { _ in finish() })
        }
        .onChange(of: touching) { _, down in if !down { finish() } }
        .onDisappear { finish() }
        .accessibilityElement(children: .ignore).accessibilityLabel("二维调色板")
        .accessibilityValue("色调 \(look.tone)，\(look.preset.monochrome ? "对比度" : "颜色") \(look.color)")
        .accessibilityHint("左右和上下拖动，也可分别使用两侧的数值调节")
    }

    private func finish() {
        if dragging { dragging = false; track(false) }
    }
}

private struct DotGrid: View {
    let look: PhotoLook
    let mini: Bool
    static let inset = 0.085

    private var tint: Color {
        switch look.preset {
        case .amber: return .orange
        case .gold: return .yellow
        case .roseGold: return .pink
        case .coolRose: return .purple
        case .standard: return .init(red: 0.42, green: 0.60, blue: 0.77)
        case .vivid: return .indigo
        case .ethereal: return .cyan
        case .quiet: return .teal
        case .neutral: return .gray
        case .natural: return .mint
        case .luminous: return .yellow
        case .dramatic: return .blue
        case .cozy: return .orange
        case .darkMono, .contrastMono: return .black
        }
    }

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let rect = CGRect(origin: .zero, size: size)
            let bounds = rect.insetBy(dx: w * Self.inset, dy: w * Self.inset)
            let center = CGPoint(x: bounds.minX + look.point.x * bounds.width,
                                 y: bounds.minY + look.point.y * bounds.height)
            context.fill(Path(rect), with: .linearGradient(Gradient(colors: [Color(white: 0.86), Color(white: 0.08)]),
                                                           startPoint: .zero, endPoint: CGPoint(x: 0, y: w)))
            context.fill(Path(rect), with: .linearGradient(Gradient(colors: [.clear, tint.opacity(0.55)]),
                                                           startPoint: .zero, endPoint: CGPoint(x: w, y: 0)))
            let steps = mini ? 10 : 16
            let pitch = bounds.width / Double(steps)
            var dots = Path()
            let r: CGFloat = mini ? 0.65 : 1.05
            for row in 0...steps {
                for col in 0...steps {
                    let x = bounds.minX + CGFloat(col) * pitch
                    let y = bounds.minY + CGFloat(row) * pitch
                    dots.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
                }
            }
            context.fill(dots, with: .color(.white.opacity(0.45)))
            if !mini {
                var guides = Path()
                guides.move(to: CGPoint(x: center.x, y: 0))
                guides.addLine(to: CGPoint(x: center.x, y: w))
                guides.move(to: CGPoint(x: 0, y: center.y))
                guides.addLine(to: CGPoint(x: w, y: center.y))
                context.stroke(guides, with: .color(.white.opacity(0.45)), lineWidth: 0.75)
            }
            let radius: CGFloat = mini ? 3 : 8
            let dot = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                              width: 2 * radius, height: 2 * radius))
            context.addFilter(.shadow(color: .black.opacity(0.4), radius: 2, y: 1))
            context.fill(dot, with: .color(.white))
        }
    }
}
#endif
