import SwiftUI
import MapKit
import Photos

enum GalleryPage: Hashable {
    case category(Scope), album(String), allAlbums, memories, search, map, storage, recent, settings
}

struct GalleryFlow: View {
    @EnvironmentObject private var library: Library
    @State private var resetID = 0
    @State private var path: [GalleryPage] = []
    private func open(_ page: GalleryPage) { path.append(page) }

    var body: some View {
        NavigationStack(path: $path) {
            Gallery(openPage: open, resetID: resetID)
                .navigationDestination(for: GalleryPage.self) { page in
                    switch page {
                    case .category, .album, .search: Gallery(page: page, openPage: open, resetID: resetID)
                    case .allAlbums: AllAlbums(open: open)
                    case .memories: MemoryPage()
                    case .map: GalleryMap()
                    case .storage, .recent, .settings: GalleryTools(page: page, open: open) { resetID += 1 }
                    }
                }
        }
        .modifier(PreviewHost())
        .onChange(of: library.status) { _, _ in path.removeAll() }
    }
}

// Limit back gestures to the content below the navigation bar. Memory pages
// reserve that area for day changes and use the same explicit back button.
extension View {
    @ViewBuilder func galleryBackButton() -> some View {
        #if os(iOS)
        navigationBarBackButtonHidden().toolbar {
            ToolbarItem(placement: .topBarLeading) { GalleryBackButton() }
        }
        #else
        self
        #endif
    }
}

struct GalleryBackButton: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Button { dismiss() } label: { Image(systemName: "chevron.left").fontWeight(.semibold) }
            .accessibilityLabel("返回")
    }
}

struct GalleryMore: View {
    let open: (GalleryPage) -> Void
    var body: some View {
        Menu {
            Button("地图相册") { open(.map) }
            Button("释放空间") { open(.storage) }
            Button("设置") { open(.settings) }
        } label: { MoreIcon() }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
        .foregroundStyle(.primary).accessibilityLabel("更多")
    }
}

// Pushed pages use the system interactive back gesture. These views are
// overlays or sheets and have no navigation controller to handle the edge.
extension View {
    func edgeBack(enabled: Bool = true, action: @escaping () -> Void) -> some View {
        simultaneousGesture(DragGesture(minimumDistance: 14, coordinateSpace: .local)
            .onEnded { gesture in
                let delta = gesture.translation
                if enabled && gesture.startLocation.x <= 24 && delta.width > 36 &&
                    delta.width > abs(delta.height) * 1.5 &&
                    (delta.width > 80 || gesture.predictedEndTranslation.width > 145) {
                    action()
                }
            }, including: enabled ? .all : .subviews)
    }
}

private struct GalleryTools: View {
    @EnvironmentObject private var library: Library
    @AppStorage("timelineMode") private var mode = TimelineMode.day
    let page: GalleryPage
    let open: (GalleryPage) -> Void
    let didReset: () -> Void
    @AppStorage("thumbnailFraction") private var savedFraction = 0.0
    @State private var confirmingReset = false
    @State private var cacheStatus: String?
    @State private var clearing = false

    var body: some View {
        List {
            if page == .settings {
                Section("照片") {
                    Picker("默认视图", selection: $mode) {
                        ForEach(TimelineMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Button("刷新图库") { Task { await library.refresh() } }.disabled(library.loading)
                    #if os(iOS)
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        Link("管理照片权限", destination: url)
                    }
                    #endif
                }
                Section {
                    Button("恢复默认设置") { confirmingReset = true }
                        .alert("恢复默认设置？", isPresented: $confirmingReset) {
                            Button("取消", role: .cancel) {}
                            Button("恢复默认") {
                                mode = .day
                                savedFraction = 0
                                didReset()
                            }
                        } message: {
                            Text("恢复按拍摄时间排序、显示全部照片和每日四列布局。照片和编辑记录不会改变。")
                        }
                }
                Section("关于相册") {
                    LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                }
            } else if page == .storage {
                Section("查看并选择要删除的项目") {
                    ForEach([Scope.videos, .screenshots], id: \.self) { category in
                        Button { open(.category(category)) } label: {
                            Label(category.rawValue, systemImage: category.icon)
                        }
                    }
                }
                Section {
                    Button("清理搜索缓存") {
                        clearing = true
                        Task {
                            do { try await ImageSearch.shared.clearCache(); cacheStatus = "已清理搜索缓存" }
                            catch { cacheStatus = "清理失败，请稍后再试。" }
                            clearing = false
                        }
                    }.disabled(clearing)
                } footer: {
                    Text(cacheStatus ?? "仅清除本机的图片识别记录。下次搜索会重新识别，不会删除照片。")
                }
            } else {
                Section {
                    Label("在系统「照片」中恢复", systemImage: "trash")
                    Text("从本应用删除的照片和视频通常会在系统「照片」的“最近删除”中保留 30 天。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Section {
                    Text("1. 打开系统「照片」，在“更多项目”或“实用工具”中轻点“最近删除”。")
                    Text("2. 解锁相簿，选择照片或视频，轻点“恢复”。")
                    Link("查看 Apple 恢复说明", destination: URL(string: "https://support.apple.com/zh-cn/124460")!)
                } header: {
                    Text("如何恢复")
                } footer: {
                    Text("iOS 未向此应用开放查看和恢复已删除照片的权限。")
                }
            }
        }
        .navigationTitle(page == .storage ? "释放空间" : page == .recent ? "最近删除" : "设置")
        .swipeBackOnSpace()
    }
}

private struct GalleryMap: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var viewer: PreviewPresenter
    @State private var thumbnails = ThumbnailLocations()
    private struct Place: Identifiable {
        let id: String
        var coordinate: CLLocationCoordinate2D
        var ids: [String]
    }
    @State private var places: [Place] = []
    @State private var ready = false

    var body: some View {
        ZStack {
            if places.isEmpty {
                if ready { ContentUnavailableView("没有带拍摄地点的照片或视频", systemImage: "map") }
                else { ProgressView() }
            } else {
                Map {
                    ForEach(places) { place in
                        Annotation("", coordinate: place.coordinate) {
                            Button {
                                viewer.open(Run(ids: place.ids), from: thumbnails)
                            } label: {
                                if let id = place.ids.first, let photo = library.snapshot.byID[id] {
                                    Picture(photo: photo).frame(width: 52, height: 52)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white, lineWidth: 2))
                                        .shadow(radius: 3)
                                        .thumbnailPosition(id)
                                        .overlay(alignment: .bottomTrailing) {
                                            Text("\(place.ids.count)").font(.caption.bold()).padding(3)
                                                .background(.regularMaterial, in: Capsule())
                                        }
                                }
                            }.buttonStyle(.plain).accessibilityLabel("浏览此处的 \(place.ids.count) 项")
                        }
                    }
                }
            }
        }.navigationTitle("地图相册")
        .task(id: library.snapshot.revision) {
            let photos = library.snapshot.photos
            let list = await Task.detached {
                var groups = [String: Place]()
                for photo in photos {
                    guard let c = photo.asset.location?.coordinate, CLLocationCoordinate2DIsValid(c) else { continue }
                    let key = "\(Int((c.latitude * 100).rounded()))-\(Int((c.longitude * 100).rounded()))"
                    groups[key, default: Place(id: key, coordinate: c, ids: [])].ids.append(photo.id)
                }
                return Array(groups.values)
            }.value
            if !Task.isCancelled { places = list; ready = true }
        }
        .onPreferenceChange(ThumbnailRects.self) { thumbnails.frames = $0 }
        .swipeBackOnSpace(enabled: places.isEmpty)
    }
}

struct ThumbnailRects: PreferenceKey {
    static let defaultValue = [String: CGRect]()
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, newest in newest })
    }
}

@Observable final class ThumbnailLocations {
    @ObservationIgnored var frames = [String: CGRect]()
    @ObservationIgnored var viewport = CGRect.zero
    @ObservationIgnored var origin = CGPoint.zero
    @ObservationIgnored private var lastMove: TimeInterval?

    @MainActor func updateOrigin(_ point: CGPoint) {
        #if os(iOS)
        let now = CACurrentMediaTime()
        if let lastMove, abs(point.y - origin.y) > 1200 * max(now - lastMove, 1.0 / 120) {
            ThumbnailLoader.shared.scrollingQuickly()
        }
        lastMove = now
        #endif
        origin = point
    }

    // Timeline frames are grid-local. Only one offset changes on scroll.
    // Album and map overlays already use global frames and a zero origin.
    var focus: String?

    func nearest(to anchor: UnitPoint) -> String? {
        let viewport = self.viewport.offsetBy(dx: -origin.x, dy: -origin.y)
        let point = CGPoint(x: viewport.minX + viewport.width * anchor.x,
                            y: viewport.minY + viewport.height * anchor.y)
        func distance(_ frame: CGRect) -> CGFloat { hypot(frame.midX - point.x, frame.midY - point.y) }
        return frames.filter { viewport.intersects($0.value) }
            .min { distance($0.value) < distance($1.value) }?.key
    }

    func visible(_ id: String) -> CGRect? {
        guard let frame = frames[id]?.offsetBy(dx: origin.x, dy: origin.y), !frame.isEmpty else { return nil }
        guard viewport.isEmpty || viewport.intersects(frame) else { return nil }
        return frame
    }
}

extension View {
    func thumbnailPosition(_ id: String) -> some View {
        background {
            GeometryReader { g in
                Color.clear.preference(key: ThumbnailRects.self, value: [id: g.frame(in: .global)])
            }
        }
    }

    func swipeBackOnSpace(enabled: Bool = true) -> some View {
        modifier(SpaceBack(enabled: enabled))
    }
}

private struct SpaceBack: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    let enabled: Bool

    func body(content: Content) -> some View {
        content.simultaneousGesture(DragGesture(minimumDistance: 16, coordinateSpace: .global)
            .onEnded { value in
                // Leave the leading edge to the navigation controller and media to their gestures.
                guard enabled, value.startLocation.x > 24,
                      GallerySwipe.direction(value.translation, predicted: value.predictedEndTranslation) == -1 else { return }
                dismiss()
            }, including: enabled ? .all : .subviews)
    }
}

@MainActor
final class PreviewPresenter: ObservableObject {
    @Published private(set) var run: Run?
    private(set) var locations = ThumbnailLocations()
    private(set) var selection: Binding<Set<String>>?
    func open(_ request: Run, from locations: ThumbnailLocations, selection: Binding<Set<String>>? = nil) {
        guard request.ids.indices.contains(request.previewIndex), run == nil else { return }
        self.locations = locations
        self.selection = selection
        run = request
    }
    func close() {
        #if os(iOS)
        GalleryOrientation.restorePortrait()
        #endif
        run = nil
        selection = nil
        locations.focus = nil
    }
}

// Keep the navigation bar and grid in their original positions during preview.
struct PreviewHost: ViewModifier {
    @StateObject private var viewer = PreviewPresenter()
    @EnvironmentObject private var library: Library
    func body(content: Content) -> some View {
        content.environmentObject(viewer)
            .allowsHitTesting(viewer.run == nil)
            .accessibilityHidden(viewer.run != nil)
            .overlay {
                if let run = viewer.run {
                    PhotoBrowser(run: run, selecting: viewer.selection != nil,
                                 selection: viewer.selection ?? .constant([]),
                                 locations: viewer.locations, close: viewer.close)
                        .id(run.id)
                        .transition(.identity)
                }
            }
            .onChange(of: library.status) { _, _ in viewer.close() }
    }
}
