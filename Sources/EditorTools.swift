#if os(iOS)
import SwiftUI
import CoreImage

enum EditPanel: String, CaseIterable {
    case looks = "风格"
    case live = "动态照片", crop = "裁切", adjust = "调节"
    case mark = "标记"
    case movie = "剪辑", music = "音乐", text = "文字", format = "画幅"

    var icon: String {
        switch self {
        case .looks: return "circle.grid.3x3.fill"
        case .crop: return "crop"
        case .adjust: return "slider.horizontal.3"
        case .mark: return "pencil.and.scribble"
        case .movie: return "scissors"
        case .live: return "livephoto"
        case .music: return "music.note"
        case .text: return "t.square"
        case .format: return "aspectratio"
        }
    }
}

struct ToolStrip: View {
    let video: Bool
    let live: Bool
    let panel: EditPanel
    let select: (EditPanel) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var tabs: [EditPanel] {
        if video { return [.movie, .music, .text, .format, .adjust, .looks] }
        return (live ? [.live] : []) + [.looks, .crop, .adjust, .mark]
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(tabs, id: \.self) { tab in
                        let selected = panel == tab && !video
                        Button { select(tab) } label: {
                            VStack(spacing: 5) {
                                Image(systemName: tab.icon).font(.system(size: video ? 21 : 19))
                                    .frame(height: 22)
                                Text(tab.rawValue).font(.system(size: 10, weight: .medium))
                            }
                            .foregroundStyle(video || selected ? Color.black : Color(white: 0.48))
                            .frame(width: selected ? 76 : 68, height: 49)
                            .background(selected ? Color.white : .clear, in: Capsule()).contentShape(Rectangle())
                        }.id(tab).accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }.padding(.horizontal, 10)
            }.scrollIndicators(.hidden)
            .onAppear { proxy.scrollTo(panel, anchor: .center) }
            .onChange(of: panel) { _, value in
                withAnimation(reduced ? nil : .snappy(duration: 0.24)) { proxy.scrollTo(value, anchor: .center) }
            }
        }.frame(maxWidth: video || live ? .infinity : 300).frame(height: 61)
    }
}

struct EditRuler: View {
    let name: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var neutral = 0.0
    var unit = ""
    var factor = 100.0
    let track: (Bool) -> Void
    @State private var start: Double?
    private var span: Double { range.upperBound - range.lowerBound }
    private var label: String { String(format: "%.0f", (value - neutral) * factor) + unit }
    var body: some View {
        GeometryReader { g in
            let w = max(1, g.size.width)
            let step = w / 36
            let offset = (value - neutral) / span * w
            Canvas { context, size in
                for tick in -36...36 {
                    let x = size.width / 2 + CGFloat(tick) * step - offset
                    let v = neutral + Double(tick) * span / 36
                    if x < 0 || x > w || v < range.lowerBound || v > range.upperBound { continue }
                    let height: CGFloat = tick == 0 ? 21 : tick % 6 == 0 ? 16 : 12
                    let rect = CGRect(x: x, y: size.height / 2 - height / 2, width: 1.3, height: height)
                    context.fill(Path(rect), with: .color(.black.opacity(tick == 0 ? 0.8 : 0.36)))
                }
                context.fill(Path(CGRect(x: w / 2 - 1, y: size.height / 2 - 14, width: 2, height: 28)), with: .color(.orange))
            }
            .overlay(alignment: .top) {
                if start != nil || value != neutral {
                    Text(label).font(.caption.monospacedDigit()).offset(y: -8)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1).onChanged { drag in
                if start == nil { start = value; track(true) }
                let next = (start ?? value) - drag.translation.width / w * span
                value = abs(next - neutral) < span * 0.008 ? neutral : min(range.upperBound, max(range.lowerBound, next))
            }.onEnded { _ in finish() })
            .onTapGesture(count: 2) { value = neutral }
        }.padding(.horizontal, 20).frame(height: 45)
        .onDisappear { finish() }
        .accessibilityElement().accessibilityLabel(name).accessibilityValue(label)
        .accessibilityAdjustableAction { direction in
            value = min(range.upperBound, max(range.lowerBound, value + (direction == .increment ? 1 : -1) * span / 100))
        }
    }
    private func finish() {
        if start != nil { start = nil; track(false) }
    }
}

struct EditorCard: View {
    let title: String
    let icon: String
    var selected = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 21))
                    .rotationEffect(.degrees(title == "垂直" ? 90 : 0)).frame(height: 23)
                Text(title).font(.system(size: 13, weight: .medium))
            }
            .frame(width: 81, height: 65)
            .background(Color(white: 0.9), in: RoundedRectangle(cornerRadius: 12))
            .overlay { if selected { RoundedRectangle(cornerRadius: 15).stroke(.orange, lineWidth: 2.5).padding(-4) } }
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct TuningPanel: View {
    struct Control: Identifiable {
        let id: String
        let icon: String
        let key: WritableKeyPath<MediaAdjustments, Double>
        let range: ClosedRange<Double>
        init(_ name: String, _ icon: String, _ key: WritableKeyPath<MediaAdjustments, Double>,
             _ range: ClosedRange<Double> = -1...1) {
            id = name
            self.icon = icon
            self.key = key
            self.range = range
        }
    }

    static let controls = [
        Control("自动", "wand.and.stars", \.autoIntensity, 0...1),
        Control("曝光", "plusminus.circle", \.exposure, -2...2),
        Control("鲜明度", "sun.max.circle", \.brilliance),
        Control("高光", "sun.max.fill", \.highlights),
        Control("阴影", "circle.bottomhalf.filled", \.shadows),
        Control("对比度", "circle.lefthalf.filled", \.contrast, 0.5...1.5),
        Control("亮度", "sun.max", \.brightness, -0.5...0.5),
        Control("黑点", "smallcircle.filled.circle", \.blackPoint),
        Control("饱和度", "drop", \.saturation, 0...2),
        Control("自然饱和度", "paintpalette", \.vibrance),
        Control("色温", "thermometer.medium", \.warmth),
        Control("色调", "eyedropper", \.tint),
        Control("锐度", "triangle", \.sharpness, 0...1.5),
        Control("清晰度", "circle.hexagongrid", \.definition, 0...1),
        Control("噪点消除", "waveform", \.smooth, 0...1),
        Control("晕影", "circle.dotted", \.vignette)
    ]
    @Binding var edit: MediaAdjustments
    let track: (Bool) -> Void
    let enhance: () -> Void
    @State private var active = controls[1]
    @Environment(\.accessibilityReduceMotion) private var reduced

    private func control(_ item: Control, proxy: ScrollViewProxy) -> some View {
        let selected = active.id == item.id
        let base = MediaAdjustments()[keyPath: item.key]
        let amount = (edit[keyPath: item.key] - base) / (item.range.upperBound - base)
        return Button {
            active = item
            if item.key == \.autoIntensity && (selected || edit.autoIntensity == 0) { enhance() }
            withAnimation(reduced ? nil : .snappy(duration: 0.22)) {
                proxy.scrollTo(item.id, anchor: .center)
            }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    Circle().fill(selected ? Color.black : Color.white)
                    Image(systemName: item.icon).font(.system(size: 20, weight: .medium))
                        .foregroundStyle(selected ? .white : .black)
                    Circle().trim(from: 0, to: min(1, abs(amount)))
                        .stroke(.orange, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90)).scaleEffect(x: amount < 0 ? -1 : 1, y: 1)
                        .padding(-3)
                }.frame(width: 42, height: 42)
                Text(item.id).font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.black : Color.secondary)
            }.frame(width: 64, height: 78).contentShape(Rectangle())
        }.accessibilityLabel(item.id).accessibilityValue(String(Int((amount * 100).rounded())))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    var body: some View {
        VStack(spacing: 7) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 2) {
                        ForEach(Self.controls) { item in control(item, proxy: proxy).id(item.id) }
                    }.padding(.horizontal, 9)
                }.scrollIndicators(.hidden).frame(height: 78)
            }
            let neutral = MediaAdjustments()[keyPath: active.key]
            let auto = active.key == \.autoIntensity
            let slider = Binding<Double>(get: { edit[keyPath: active.key] }, set: { value in
                if auto { edit.autoIntensity = value }
                else { edit.setManual(active.key, value: value) }
            })
            HStack(spacing: 0) {
                EditRuler(name: active.id, value: slider, range: active.range,
                          neutral: neutral, factor: 100 / (active.range.upperBound - neutral), track: track)
                    .id(active.id).disabled(auto && edit.automatic == nil)
                    .opacity(auto && edit.automatic == nil ? 0.35 : 1)
                Button {
                    if auto { edit.setAutomatic(nil) }
                    else { edit.setManual(active.key, value: neutral) }
                } label: {
                    Image(systemName: "arrow.counterclockwise").frame(width: 44, height: 44)
                }.accessibilityLabel("重置" + active.id).disabled(edit[keyPath: active.key] == neutral)
            }.padding(.horizontal, 10)
        }
    }
}

struct CropTools: View {
    @Binding var edit: MediaAdjustments
    let live: Bool
    let track: (Bool) -> Void
    let screenRatio: CGFloat
    @State private var tool = 0
    private let labels = ["画幅", "旋转", "水平", "垂直", "缩放"]
    private let symbols = ["aspectratio", "rotate.3d", "rectangle.compress.vertical", "rectangle.compress.vertical", "plus.magnifyingglass"]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { edit.mirrored.toggle() } label: {
                    Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right").frame(width: 44, height: 44)
                }.accessibilityLabel("水平翻转")
                Spacer()
                Button("还原") { edit.resetCrop() }
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(.orange)
                    .frame(minWidth: 60, minHeight: 44).accessibilityLabel("还原裁切")
                Spacer()
                Button {
                    var next = edit
                    next.turns = (next.turns + 1) % 4
                    swap(&next.horizontal, &next.vertical)
                    next.vertical = 1 - next.vertical
                    if next.ratio > 0 && !live {
                        next.ratio = 1 / next.ratio
                        if next.cropPreset == "全屏" { next.cropPreset = "横向全屏" }
                        else if next.cropPreset == "横向全屏" { next.cropPreset = "全屏" }
                        else if next.cropPreset.contains(":") {
                            next.cropPreset = next.cropPreset.split(separator: ":").reversed().joined(separator: ":")
                        }
                    }
                    edit = next
                } label: { Image(systemName: "rotate.left").frame(width: 44, height: 44) }
                    .accessibilityLabel("向左旋转九十度")
            }.font(.system(size: 20)).padding(.horizontal, 12)
            Group {
                switch tool {
                case 0: ratios
                case 1: EditRuler(name: "旋转", value: $edit.rotation, range: -45...45, unit: "°", factor: 1, track: track)
                case 2: EditRuler(name: "水平", value: $edit.keystoneX, range: -0.27...0.27, factor: 370, track: track)
                case 3: EditRuler(name: "垂直", value: $edit.keystoneY, range: -0.27...0.27, factor: 370, track: track)
                default: EditRuler(name: "缩放", value: $edit.zoom, range: 1...4, neutral: 1, unit: "%", track: track)
                }
            }.frame(height: 58)
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(labels.indices, id: \.self) { i in
                        EditorCard(title: labels[i], icon: symbols[i], selected: tool == i) { tool = i }
                    }
                }.padding(.horizontal, 14).padding(.vertical, 7)
            }.scrollIndicators(.hidden).frame(height: 79)
        }
    }

    @ViewBuilder private var ratios: some View {
        if live {
            Text("实况保留原画幅，可捏合缩放或拖动取景").font(.footnote)
        } else {
            ScrollView(.horizontal) {
                HStack {
                    ForEach(["自由", "原始", "全屏", "横向全屏", "1:1", "3:4", "4:3", "4:5", "5:4", "16:9", "9:16"], id: \.self) { label in
                        Button {
                            var next = edit
                            if label != "自由" {
                                let parts = label.split(separator: ":").compactMap { Double($0) }
                                if label == "全屏" { next.ratio = screenRatio }
                                else if label == "横向全屏" { next.ratio = 1 / screenRatio }
                                else { next.ratio = parts.count == 2 ? parts[0] / parts[1] : 0 }
                                next.horizontal = 0.5
                                next.vertical = 0.5
                                next.zoom = 1
                            }
                            next.cropPreset = label
                            edit = next
                        } label: {
                            Text(label).font(.system(size: 13, weight: edit.cropPreset == label ? .medium : .regular))
                                .foregroundStyle(edit.cropPreset == label ? .black : .gray)
                                .padding(.horizontal, 12).frame(height: 29)
                                .background(edit.cropPreset == label ? Color.black.opacity(0.055) : .clear, in: Capsule())
                                .frame(height: 44).contentShape(Rectangle())
                        }
                    }
                }.padding(.horizontal, 10)
            }.scrollIndicators(.hidden).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct StyleSample: View {
    let image: CIImage?
    let response: StyleResponse?
    let preset: PhotoLook.Preset
    @State private var thumbnail: CGImage?
    var body: some View {
        Color.gray.opacity(0.16).overlay {
            if let thumbnail { Image(decorative: thumbnail, scale: 1).resizable().scaledToFill() }
        }.clipped().task(id: image) {
            guard let image else { return }
            var value = MediaAdjustments()
            value.look = PhotoLook(preset: preset)
            value.styleResponse = response
            value.ratio = 1
            let adjusted = value.render(image, outputSize: CGSize(width: 150, height: 150))
            let cg = await Task.detached { EditSource.context.createCGImage(adjusted, from: adjusted.extent) }.value
            if !Task.isCancelled { thumbnail = cg }
        }
    }
}

struct MarkTray: View {
    @Binding var tool: EditorMark.Tool
    @Binding var ink: Int
    @Binding var width: Double
    let insert: (EditorMark.Tool) -> Void
    @State private var options = false
    var body: some View {
        VStack(spacing: 8) {
            if options {
                HStack {
                    ForEach(EditorMark.inks.indices, id: \.self) { i in
                        Button { ink = i } label: {
                            Circle().fill(Color(cgColor: EditorMark.inks[i])).frame(width: 21, height: 21)
                                .overlay(Circle().stroke(ink == i ? Color.orange : .gray, lineWidth: ink == i ? 2 : 0.5))
                                .frame(width: 28, height: 44)
                        }.accessibilityLabel(["红色", "白色", "黑色", "黄色", "蓝色", "绿色"][i])
                    }
                    Slider(value: $width, in: 0.003...0.045).tint(.black).accessibilityLabel("笔画粗细")
                }
            }
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(EditorMark.Tool.allCases, id: \.self) { item in
                    Button {
                        if item == .text || item == .sticker { insert(item) }
                        else { options = item == tool ? !options : false; tool = item }
                    } label: {
                        instrument(item).frame(maxWidth: .infinity).frame(height: 72, alignment: .bottom)
                            .offset(y: tool == item ? 0 : 14).contentShape(Rectangle())
                    }.accessibilityLabel(item.rawValue)
                }
            }.padding(.horizontal, 14).frame(height: 74)
                .background(.white, in: RoundedRectangle(cornerRadius: 17)).clipped()
        }.padding(.horizontal, 12)
    }

    @ViewBuilder private func instrument(_ item: EditorMark.Tool) -> some View {
        let shade = LinearGradient(colors: [.gray.opacity(0.23), .white, .gray.opacity(0.22)], startPoint: .leading, endPoint: .trailing)
        if item == .sticker {
            Image(systemName: "face.smiling.fill").font(.system(size: 29)).foregroundStyle(.yellow).padding(.bottom, 19)
        } else if item == .pen {
            VStack(spacing: 0) {
                Image(systemName: "triangle.fill").font(.system(size: 12)).foregroundStyle(Color(cgColor: EditorMark.inks[ink]))
                Rectangle().fill(shade).frame(width: 13, height: 21)
                Rectangle().fill(Color(cgColor: EditorMark.inks[ink])).frame(width: 21, height: 4)
                Rectangle().fill(shade).frame(width: 21, height: 26)
            }
        } else {
            RoundedRectangle(cornerRadius: 4).fill(shade).frame(width: 27, height: 60)
                .overlay(alignment: .top) {
                    switch item {
                    case .mosaic: Image(systemName: "checkerboard.rectangle").foregroundStyle(.cyan).padding(.top, 7)
                    case .eraser: RoundedRectangle(cornerRadius: 4).fill(.pink.gradient.opacity(0.5)).frame(height: 23)
                    case .text: Image(systemName: "t.square").padding(.top, 12)
                    case .signature: Image(systemName: "signature").resizable().scaledToFit().frame(width: 22).padding(.top, 12)
                    default: Image(systemName: "square.on.circle").padding(.top, 12)
                    }
                }.foregroundStyle(.gray)
        }
    }
}
#endif
