import SwiftUI
@preconcurrency import Photos
#if os(iOS)
import UIKit
typealias PhotoImage = UIImage
#else
import AppKit
typealias PhotoImage = NSImage
#endif

extension Mark {
    var ink: Color {
        switch self {
        case .keep: return .primary
        case .collect: return .indigo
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
                Color.secondary.opacity(0.09)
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
            Image(systemName: icon).font(.system(size: 22, weight: .semibold)).foregroundStyle(.indigo)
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
                        Capsule().fill(.indigo).frame(width: proxy.size.width * CGFloat(session.index + 1) / CGFloat(session.ids.count))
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
                Text("仅做标记，返回图库后统一处理").font(.footnote).foregroundStyle(.secondary)
            } else {
                Spacer()
                EmptyState(icon: "checkmark.circle", title: session.current == nil ? "已筛完这一组" : "照片已不可用",
                           detail: "返回图库，核对归类和待删除的照片。")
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
    var body: some View {
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay { Picture(photo: photo) }
            .overlay(alignment: .topTrailing) {
                if let selected {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .symbolRenderingMode(.palette).foregroundStyle(.white, .indigo)
                        .background(.black.opacity(0.3), in: Circle()).padding(8)
                } else if let mark {
                    Image(systemName: mark.icon).font(.system(size: 13, weight: .bold))
                        .foregroundStyle(mark.ink).frame(width: 28, height: 28)
                        .background(.regularMaterial, in: Circle()).padding(6)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if photo.favorite {
                    Image(systemName: "heart.fill").font(.caption).foregroundStyle(.white).shadow(radius: 2).padding(8)
                }
            }
            .overlay { if selected == true { Rectangle().strokeBorder(.indigo, lineWidth: 4) } }
            .contentShape(Rectangle())
    }
}

struct GridLayout {
    static let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)
}
