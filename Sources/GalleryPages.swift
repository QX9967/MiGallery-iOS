import SwiftUI
import MapKit
import Photos

enum GalleryPage: Hashable {
    case category(Scope), album(String), search, map, storage, recent, settings
}

struct GalleryFlow: View {
    @EnvironmentObject private var library: Library
    @State private var path: [GalleryPage] = []
    private func open(_ page: GalleryPage) { path.append(page) }

    var body: some View {
        NavigationStack(path: $path) {
            Gallery(openPage: open)
                .navigationDestination(for: GalleryPage.self) { page in
                    switch page {
                    case .category, .album, .search: Gallery(page: page, openPage: open)
                    case .map: GalleryMap()
                    case .storage, .recent, .settings: GalleryTools(page: page, open: open)
                    }
                }
        }
        .onChange(of: library.status) { _, _ in path.removeAll() }
    }
}

struct GalleryMore: View {
    let open: (GalleryPage) -> Void
    var body: some View {
        Menu {
            Button("地图相册") { open(.map) }
            Button("释放空间") { open(.storage) }
            Button("最近删除") { open(.recent) }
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
    @State private var cacheStatus: String?
    @State private var clearing = false
    @State private var review: Mark?

    var body: some View {
        List {
            if page == .settings {
                Section("照片") {
                    Picker("默认视图", selection: $mode) {
                        ForEach(TimelineMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Button("待归类") { review = .collect }
                    Button("刷新图库") { Task { await library.refresh() } }.disabled(library.loading)
                    #if os(iOS)
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        Link("管理照片权限", destination: url)
                    }
                    #endif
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
                    Text("iOS 不允许此应用读取“最近删除”。请打开系统「照片」，在“更多项目”或“实用工具”中找到“最近删除”，解锁后选择要恢复的照片或视频。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(page == .storage ? "释放空间" : page == .recent ? "最近删除" : "设置")
        .sheet(item: $review) { Review(mark: $0) }
    }
}

private struct GalleryMap: View {
    @EnvironmentObject private var library: Library
    @State private var run: Run?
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
                            Button { run = Run(ids: place.ids, previewIndex: 0) } label: {
                                if let id = place.ids.first, let photo = library.snapshot.byID[id] {
                                    Picture(photo: photo).frame(width: 52, height: 52)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white, lineWidth: 2))
                                        .shadow(radius: 3)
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
        .fullScreenCover(item: $run) { item in
            PhotoBrowser(run: item, selecting: false, selection: .constant([])) { run = nil }
        }
    }
}
