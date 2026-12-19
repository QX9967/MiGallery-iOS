import SwiftUI
@preconcurrency import Photos
#if os(iOS)
import UIKit
import AVFoundation
import UniformTypeIdentifiers
#endif

// Updating visible hit regions while scrolling should not rebuild the timeline.
final class TileHitMap {
    var frames: [String: CGRect] = [:]
}

struct TileFrames: PreferenceKey {
    static let defaultValue = [String: CGRect]()
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

#if os(iOS)
// Installed on the containing scroll view only while selecting. A vertical
// gesture fails immediately so the scroll view can continue scrolling.
struct SweepHost: UIViewRepresentable {
    let hitMap: TileHitMap
    @Binding var selection: Set<String>
    let reserveEdge: Bool

    final class Anchor: UIView, UIGestureRecognizerDelegate {
        weak var scroll: UIScrollView?
        var host: SweepHost?
        var sweep = SweepSelection()
        lazy var pan: UIPanGestureRecognizer = {
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
            recognizer.maximumNumberOfTouches = 1
            recognizer.delegate = self
            return recognizer
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detach(); return }
            var ancestor = superview
            while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
            guard let container = ancestor as? UIScrollView, container !== scroll else { return }
            detach()
            scroll = container
            container.addGestureRecognizer(pan)
            container.panGestureRecognizer.require(toFail: pan)
        }

        func detach() {
            scroll?.removeGestureRecognizer(pan)
            scroll = nil
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === pan, let host else { return false }
            let delta = pan.translation(in: self)
            guard abs(delta.x) > abs(delta.y) else { return false }
            let point = pan.location(in: self)
            let origin = CGPoint(x: point.x - delta.x, y: point.y - delta.y)
            guard !host.reserveEdge || origin.x > 24 else { return false }
            return sweep.begin(at: origin, frames: host.hitMap.frames, selected: host.selection)
        }

        @objc func handle(_ pan: UIPanGestureRecognizer) {
            guard let host else { return }
            if pan.state == .began || pan.state == .changed || pan.state == .ended {
                var result = host.selection
                sweep.move(to: pan.location(in: self), frames: host.hitMap.frames, selection: &result)
                if result != host.selection { host.selection = result }
            }
            if pan.state != .began && pan.state != .changed { sweep = SweepSelection() }
        }
    }
    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: Anchor, context: Context) { view.host = self }
    static func dismantleUIView(_ view: Anchor, coordinator: ()) { view.detach(); view.host = nil }
}

final class ShareFiles: Identifiable {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private(set) var urls: [URL] = []
    deinit { try? FileManager.default.removeItem(at: directory) }

    func append(_ photo: Photo) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("Gallery-\(urls.count + 1)")
        if photo.video {
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.version = .current
            let session: AVAssetExportSession = try await withCheckedThrowingContinuation { continuation in
                PHImageManager.default().requestExportSession(forVideo: photo.asset, options: options,
                    exportPreset: AVAssetExportPresetHighestQuality) { session, _ in
                        if let session { continuation.resume(returning: session) }
                        else { continuation.resume(throwing: EditError("视频暂时无法导出，请检查网络。")) }
                    }
            }
            try Task.checkCancellation()
            let url = file.appendingPathExtension("mov")
            try await withTaskCancellationHandler {
                if #available(iOS 18, *) {
                    try await session.export(to: url, as: .mov)
                } else {
                    session.outputFileType = .mov
                    session.outputURL = url
                    await session.export()
                    guard session.status == .completed else { throw session.error ?? EditError("视频导出失败。") }
                }
            } onCancel: { session.cancelExport() }
            urls.append(url)
        } else {
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.version = .current
            options.deliveryMode = .highQualityFormat
            let (data, type): (Data, String) = try await withCheckedThrowingContinuation { continuation in
                PHImageManager.default().requestImageDataAndOrientation(for: photo.asset, options: options) { data, uti, _, _ in
                    if let data, let uti { continuation.resume(returning: (data, uti)) }
                    else { continuation.resume(throwing: EditError("照片暂时无法读取，请检查网络。")) }
                }
            }
            try Task.checkCancellation()
            let url = file.appendingPathExtension(UTType(type)?.preferredFilenameExtension ?? "jpg")
            try data.write(to: url, options: .atomic)
            urls.append(url)
        }
    }
}

private struct SystemShare: UIViewControllerRepresentable {
    let files: ShareFiles
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let activity = UIActivityViewController(activityItems: files.urls, applicationActivities: nil)
        activity.completionWithItemsHandler = { [files] _, _, _, _ in _ = files.urls }
        return activity
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct ShareSelection: View {
    @Environment(\.dismiss) private var dismiss
    let photos: [Photo]
    @State private var payload: ShareFiles?
    @State private var allowStill = false
    private var needsChoice: Bool { !allowStill && photos.contains(where: \.live) }
    @State private var completed = 0
    @State private var problem: String?
    var body: some View {
        VStack(spacing: 18) {
            if let problem {
                Text(problem)
            } else if needsChoice {
                Text("实况照片将分享静态画面").font(.headline)
                Text("原件的动态画面和声音会保留在图库中。")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("继续分享") { allowStill = true }.buttonStyle(.borderedProminent)
            } else {
                Text("正在准备分享 · \(completed) / \(photos.count)").font(.headline)
                ProgressView(value: Double(completed), total: Double(max(1, photos.count)))
            }
            Button(problem == nil ? "取消" : "关闭") { dismiss() }
        }.padding(24)
        .edgeBack { dismiss() }
        .presentationDetents([.height(235)])
        .task(id: needsChoice) {
            guard !needsChoice, payload == nil, completed == 0 else { return }
            guard !photos.isEmpty else { problem = "所选项目已不可用。"; return }
            let files = ShareFiles()
            do {
                for photo in photos {
                    try Task.checkCancellation()
                    try await files.append(photo)
                    completed += 1
                }
                try Task.checkCancellation()
                payload = files
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
        .sheet(item: $payload, onDismiss: { dismiss() }) { SystemShare(files: $0) }
    }
}
#endif

struct CreationSheet: View {
    @Environment(\.dismiss) private var dismiss
    let count: Int
    var body: some View {
        VStack(spacing: 18) {
            HStack {
                Text("创作").font(.title3.weight(.medium))
                Text("已选择 \(count) 项").foregroundStyle(.secondary).font(.footnote)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 36, height: 36).background(.quaternary, in: Circle())
                }.buttonStyle(.plain).accessibilityLabel("关闭")
            }
            HStack(spacing: 12) {
                Image(systemName: "doc.richtext").font(.title2)
                Text("生成 PDF")
                Spacer()
                Text("暂未开放").font(.footnote)
            }.padding(16).foregroundStyle(.secondary).background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
        }.padding(20).edgeBack { dismiss() }
            .presentationDetents([.height(205)]).presentationDragIndicator(.visible)
    }
}
