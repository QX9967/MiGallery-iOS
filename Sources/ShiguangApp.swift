import SwiftUI
import Photos
#if os(iOS)
import UIKit

@MainActor
final class GalleryOrientation: NSObject, UIApplicationDelegate {
    private static var mask: UIInterfaceOrientationMask = .portrait
    private static weak var activeScene: UIWindowScene?
    private static var generation = 0

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.mask
    }

    static func toggle(onFailure: @escaping () -> Void) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) else { onFailure(); return }
        activeScene = scene
        let landscape: Bool
        if #available(iOS 26, *) { landscape = scene.effectiveGeometry.interfaceOrientation.isLandscape }
        else { landscape = scene.interfaceOrientation.isLandscape }
        request(landscape ? .portrait : .landscapeRight, scene: scene, onFailure: onFailure)
    }

    static func restorePortrait() {
        guard let scene = activeScene else { return }
        activeScene = nil
        request(.portrait, scene: scene, onFailure: nil)
    }

    private static func request(_ target: UIInterfaceOrientationMask, scene: UIWindowScene,
                                onFailure: (() -> Void)?) {
        let old = mask
        mask = target
        generation += 1
        let token = generation
        let root = scene.keyWindow?.rootViewController
        root?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { _ in
            Task { @MainActor in
                guard token == generation, let onFailure else { return }
                mask = old
                root?.setNeedsUpdateOfSupportedInterfaceOrientations()
                onFailure()
            }
        }
    }
}
#endif

@main
struct ShiguangApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(GalleryOrientation.self) private var orientation
    #endif
    @StateObject private var library = Library()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            GalleryFlow().environmentObject(library).tint(.blue)
                #if os(iOS)
                .onChange(of: library.status) { _, _ in ThumbnailLoader.shared.clear() }
                #endif
                .onChange(of: phase, initial: true) { _, next in
                    if next == .active && !library.loading { Task { await library.refresh() } }
                }
        }
    }
}

enum Scope: String, CaseIterable {
    case all = "全部照片", favorites = "收藏", screenshots = "截屏录屏", videos = "视频"
    case live = "实况照片", portrait = "人像", panorama = "全景", slowMotion = "慢动作", timeLapse = "延时摄影"
    var icon: String {
        switch self {
        case .all: return "photo.on.rectangle"
        case .live: return "livephoto"
        case .portrait: return "person.crop.rectangle"
        case .panorama: return "pano"
        case .slowMotion: return "slowmo"
        case .timeLapse: return "timelapse"
        case .screenshots: return "viewfinder"
        case .favorites: return "heart.fill"
        case .videos: return "video.fill"
        }
    }
}

struct Run: Identifiable {
    let id = UUID()
    let ids: [String]
    var previewIndex = 0
    var memory = false
}

struct PhotoGroup: Identifiable {
    let id: String
    let title: String
    var albums: [String] = []
    var photos: [Photo]
}

struct Gallery: View {
    @EnvironmentObject private var library: Library
    @Environment(\.accessibilityReduceMotion) private var reduced
    var page: GalleryPage? = nil
    let openPage: (GalleryPage) -> Void
    let resetID: Int
    @Environment(\.dismiss) private var dismiss
    @State private var byAddition = false
    @State private var filter = TimelineFilter.all
    @State private var cameraIDs: Set<String>?
    @State private var timelineCache = TimelineCache()
    @State private var creating = false
    @State private var sharing = false
    @Environment(\.displayScale) private var displayScale
    @Namespace private var gridSpace
    private var scope: Scope { if case .category(let value) = page { return value }; return .all }
    private var albumID: String? { if case .album(let id) = page { return id }; return nil }
    private var searching: Bool { page == .search }
    @Namespace private var tabSelection
    @State private var albums = false
    @State private var motion = TabMotion()
    @State private var query = ""
    @State private var scenes = SceneResults()
    @State private var indexedTerm = ""
    @State private var feedback = 0
    @Environment(\.scenePhase) private var phase
    @FocusState private var focused: Bool
    @AppStorage("timelineMode") private var mode = TimelineMode.day
    @State private var selecting = false
    @State private var selection = Set<String>()
    @EnvironmentObject private var viewer: PreviewPresenter
    @State private var thumbnails = ThumbnailLocations()
    @AppStorage("thumbnailFraction") private var savedFraction = 0.0
    @State private var pinchFraction: Double?
    private var baseFraction: Double { savedFraction > 0 ? ThumbnailZoom(savedFraction).snapped.fraction : 1 / Double(mode.columns) }
    private var zoom: ThumbnailZoom { ThumbnailZoom(pinchFraction ?? baseFraction) }
    @State private var tapGuard = PinchTapGuard()
    @State private var adding: AssetBatch?
    private var run: Run? { viewer.run }

    var body: some View {
        Group {
            if !library.allowed { welcome }
            else if library.loading && library.snapshot.photos.isEmpty { ProgressView("正在读取图库") }
            else { gallery }
        }
        .animation(reduced ? nil : .easeInOut(duration: 0.18), value: selecting)
        .animation(animation, value: filter)
        .animation(animation, value: byAddition)
        .animation(animation, value: mode)
        .sensoryFeedback(.impact(weight: .medium), trigger: feedback)
        .modifier(PageHeader(secondary: page != nil, covered: selecting,
                             searching: searching, menus: { timelineMenus }))
        .onChange(of: resetID) { _, _ in
            filter = .all
            byAddition = false
        }
        .onAppear { if searching && !selecting && run == nil { focused = true } }
        .task(id: filter == .camera ? library.snapshot.revision : nil) {
            guard filter == .camera else { cameraIDs = nil; return }
            let ids = await library.snapshot.cameraIDs()
            if !Task.isCancelled {
                cameraIDs = ids
                if selecting && run == nil { selection.formIntersection(ids) }
            }
        }
        .task(id: searchKey) { await searchImages() }
        .contentShape(Rectangle())
        .edgeBack(enabled: page != nil && selecting && run == nil && !library.saving) {
            selection.removeAll()
            selecting = false
            dismiss()
        }
        .allowsHitTesting(run == nil && !library.saving)
        .accessibilityHidden(run != nil)
        .onChange(of: run?.id) { _, id in
            if id == nil && selecting { selection.formIntersection(filtered.map(\.id)) }
        }
        .sheet(isPresented: $creating) { CreationSheet(count: selection.count) }
        #if os(iOS)
        .sheet(isPresented: $sharing) { ShareSelection(photos: filtered.filter { selection.contains($0.id) }) }
        #endif
        .sheet(item: $adding) { batch in
            AlbumPicker(batch: batch) { selection.removeAll(); selecting = false }
        }
        .onChange(of: library.status) { _, _ in
            timelineCache = TimelineCache()
            creating = false
            sharing = false
            selection.removeAll()
            selecting = false
            adding = nil
        }
        .alert("操作提示", isPresented: Binding(get: { run == nil && adding == nil && library.message != nil },
                                             set: { if !$0 { library.message = nil } })) {
            Button("知道了") { library.message = nil }
        } message: { Text(library.message ?? "") }
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            EmptyState(icon: "photo.stack", title: "相册",
                       detail: "请选择允许访问的照片和视频。删除前会请你确认。")
            if library.status == .notDetermined {
                Button("选择照片和视频") { Task { await library.refresh(request: true) } }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            } else {
                settings
            }
        }
    }
    @ViewBuilder private var settings: some View {
        #if os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            Link("设置照片权限", destination: url).frame(minHeight: 44)
        }
        #else
        Text("请在系统设置中允许访问照片")
        #endif
    }

    private var animation: Animation? { reduced ? nil : .easeInOut(duration: 0.2) }
    private var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private struct SearchKey: Equatable {
        let term: String
        let revision: UUID
        let active: Bool
    }

    private var searchKey: SearchKey {
        SearchKey(term: searchTerm, revision: library.snapshot.revision,
                  active: searching && phase == .active && !selecting && run == nil && adding == nil && !library.loading)
    }

    private func searchImages() async {
        let key = searchKey
        let labels = SceneWords.labels(for: key.term)
        if key.term != indexedTerm || !library.allowed {
            scenes = SceneResults()
            indexedTerm = key.term
        }
        guard key.active, !labels.isEmpty, library.allowed else { return }
        do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
        await ImageSearch.shared.run(library.snapshot.photos, labels: labels) { update in
            guard !Task.isCancelled && key == searchKey else { return }
            scenes = update
        }
    }

    @ViewBuilder private var searchStatus: some View {
        if searching && !selecting {
            if searchTerm.isEmpty {
                HStack {
                    ForEach(["海", "猫", "花", "日落", "美食"], id: \.self) { word in
                        Button(word) { query = word; focused = false }
                            .buttonStyle(.plain).padding(.horizontal, 12).padding(.vertical, 7)
                            .background(.background, in: Capsule())
                    }
                }.font(.subheadline).padding(.vertical, 8)
            } else if indexedTerm == searchTerm && scenes.total > 0 {
                HStack {
                    if scenes.running {
                        ProgressView().controlSize(.small)
                        Text("正在本机识别 · \(scenes.scanned) / \(scenes.total)")
                    } else {
                        Text("已识别 \(scenes.scanned - scenes.skipped) 张照片")
                        if scenes.skipped > 0 { Text("跳过 \(scenes.skipped) 张不可用图片") }
                    }
                }.font(.caption).foregroundStyle(.secondary).padding(.vertical, 6)
            }
        }
    }

    // Selection and preview changes leave the timeline intact. Retain only
    // the current grouping and invalidate it when its inputs change.
    private final class TimelineCache {
        struct Key: Equatable {
            let revision: UUID
            let page: GalleryPage?
            let today: PhotoDay
            let mode: TimelineMode
            let filter: TimelineFilter
            let byAddition: Bool
            let cameraIDs: Set<String>?
            let searchTerm: String
            let matches: Set<String>
        }

        var key: Key?
        var items: [Photo] = []
        var groups: [PhotoGroup] = []
    }

    private var projection: TimelineCache {
        let key = TimelineCache.Key(revision: library.snapshot.revision, page: page,
                                    today: PhotoDay(Date(), calendar: Calendar(identifier: .gregorian)),
                                    mode: zoom.grouping(mode), filter: filter, byAddition: byAddition,
                                    cameraIDs: filter == .camera ? cameraIDs : nil,
                                    searchTerm: searchTerm, matches: indexedTerm == searchTerm ? scenes.matches : [])
        if timelineCache.key != key {
            timelineCache.items = filtered
            timelineCache.groups = sections(timelineCache.items, today: key.today, mode: key.mode)
            timelineCache.key = key
        }
        return timelineCache
    }

    private var filtered: [Photo] {
        var photos = albumID.map { (library.snapshot.albumPhotos[$0] ?? []).compactMap { library.snapshot.byID[$0] } }
            ?? library.snapshot.photos(in: scope)
        if byAddition {
            let ids = Set(photos.map(\.id))
            photos = library.snapshot.additionOrder.compactMap { ids.contains($0) ? library.snapshot.byID[$0] : nil }
        }
        switch filter {
        case .all: break
        case .camera: photos = photos.filter { cameraIDs?.contains($0.id) == true }
        case .unfiled: photos = photos.filter { library.snapshot.albumNames[$0.id] == nil }
        }
        let term = searchTerm
        guard !term.isEmpty else { return photos }
        let dateQuery = term.first?.isNumber == true || "年月日".contains(term)
        return photos.filter { photo in
            (indexedTerm == term && scenes.matches.contains(photo.id))
                || library.snapshot.albumNames[photo.id]?.localizedCaseInsensitiveContains(term) == true
                || (dateQuery && photo.day?.matches(term) == true) || (photo.favorite && "收藏".contains(term))
                || (photo.video && "视频".contains(term)) || (photo.screenshot && "截屏录屏".contains(term))
        }
    }

    private func sections(_ items: [Photo], today: PhotoDay, mode: TimelineMode) -> [PhotoGroup] {
        if mode == .flat { return items.isEmpty ? [] : [PhotoGroup(id: "flat", title: "", photos: items)] }
        var result = [PhotoGroup]()
        for photo in items {
            let date = byAddition ? photo.addedDay : photo.day
            let title = date?.title(mode) ?? "日期未知"
            if result.last?.id != title {
                var label = title
                if mode == .day, let date, date.year == today.year {
                    label = date == today ? "今天" : "\(date.month)月\(date.day)日"
                }
                result.append(PhotoGroup(id: title, title: label, photos: []))
            }
            let last = result.count - 1
            if mode == .day, albumID == nil, result[last].albums.count < 2,
               let name = library.snapshot.albumNames[photo.id], !result[last].albums.contains(name) {
                result[last].albums.append(name)
            }
            result[last].photos.append(photo)
        }
        return result
    }

    private var gallery: some View {
        ZStack(alignment: .bottom) {
            if page == nil {
                GalleryPager(albums: $albums, motion: motion, enabled: !selecting && run == nil) {
                    timeline
                } albumView: {
                    AlbumHome(categories: library.snapshot.categories,
                              openScope: { if motion.acceptsTap { openPage(.category($0)) } },
                              openAlbum: { if motion.acceptsTap { openPage(.album($0)) } },
                              openPage: { if motion.acceptsTap { openPage($0) } })
                }
            } else {
                timeline
            }
            if selecting { selectionBar.transition(.move(edge: .bottom).combined(with: .opacity)) }
            else if page == nil { tabs.transition(.scale(scale: 0.9).combined(with: .opacity)) }
        }
        .background(Color.galleryCanvas.ignoresSafeArea())
        .onChange(of: library.loading) { _, loading in
            guard !loading, selecting else { return }
            if run == nil { selection.formIntersection(filtered.map(\.id)) }
            else { selection.formIntersection(library.snapshot.byID.keys) }
        }
    }

    private var timeline: some View {
        GeometryReader { viewport in
            timelineContent(width: viewport.size.width)
                .frame(width: viewport.size.width, height: viewport.size.height)
        }
    }

    private func timelineContent(width gridWidth: CGFloat) -> some View {
        let data = projection
        let items = data.items
        let groups = data.groups
        let layout = zoom
        let columns = gridWidth > 0
            ? Array(repeating: GridItem(.fixed(layout.side(in: gridWidth)), spacing: ThumbnailZoom.gap), count: layout.columns)
            : GridLayout.columns(layout.columns, gap: ThumbnailZoom.gap)
        return VStack(spacing: 0) {
            if page == nil || selecting || searching { header(items) }
            searchStatus
            if library.status == .limited {
                HStack {
                    Text("仅显示已授权的照片")
                    Spacer()
                    settings
                }.font(.footnote).padding(.horizontal)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    if selecting || !searching {
                        Text(pageTitle).font(.system(size: 30, weight: .regular))
                            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 25).padding(.vertical, 10)
                    }
                    if filter == .camera && cameraIDs == nil {
                        ProgressView("正在筛选相机照片").padding(.top, 60)
                    } else if items.isEmpty && !(searching && scenes.running) {
                        EmptyState(icon: "photo.on.rectangle", title: searching ? "没有匹配的照片" : "暂无照片",
                                   detail: searching ? "试试海、猫、日落、日期或收藏。" : "切换分类或下拉刷新图库。")
                            .padding(.top, 60)
                    }
                    timelineGrid(groups, columns: columns, layout: layout, width: gridWidth,
                                 thumbnailSide: layout.pixelSide(width: gridWidth, displayScale: displayScale))
                        .coordinateSpace(name: gridSpace)
                        .background {
                            GeometryReader { grid in
                                Color.clear.onChange(of: grid.frame(in: .global).origin, initial: true) { _, point in
                                    thumbnails.updateOrigin(point)
                                }
                            }
                        }
                        #if os(iOS)
                        .background {
                            if selecting && run == nil {
                                SweepHost(hitMap: thumbnails, selection: $selection, reserveEdge: page != nil)
                            }
                        }
                        #endif
                    if !items.isEmpty {
                        Text("\(items.count) 项").font(.footnote).foregroundStyle(.secondary).padding().padding(.bottom, 80)
                    }
                }
                .background {
                    GeometryReader { geometry in
                        Color.clear.onChange(of: geometry.frame(in: .global), initial: true) { _, frame in
                            thumbnails.viewport = frame
                        }
                    }
                }
                .onChange(of: thumbnails.focus) { _, id in
                    guard let id, thumbnails.visible(id) == nil else { return }
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { center(id, using: proxy) }
                }
                .overlay(alignment: .trailing) {
                    if groups.count > 5 && !selecting {
                        DateScrubber(groups: groups) { id in
                            #if os(iOS)
                            ThumbnailLoader.shared.scrollingQuickly()
                            #endif
                            var transaction = Transaction()
                            transaction.disablesAnimations = true
                            withTransaction(transaction) { proxy.scrollTo(id, anchor: .top) }
                        }
                            .id(mode).padding(.top, 90).padding(.bottom, 86)
                    }
                }
                .ignoresSafeArea(edges: .bottom)
                .scrollDismissesKeyboard(.immediately)
                .scrollIndicators(.hidden)
                .refreshable { await library.refresh() }
                .modifier(GridPinch(base: baseFraction, layout: layout, guardTap: tapGuard,
                                    locations: thumbnails, intermediate: $pinchFraction) { fraction, target in
                    savedFraction = fraction
                    if let target, thumbnails.visible(target) == nil {
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { center(target, using: proxy) }
                    }
                })
                .simultaneousGesture(DragGesture(minimumDistance: 18, coordinateSpace: .global)
                    .onEnded { value in
                        guard page != nil, !selecting, run == nil, tapGuard.acceptsTap,
                              thumbnails.viewport.contains(value.startLocation),
                              GallerySwipe.direction(value.translation, predicted: value.predictedEndTranslation) == -1
                        else { return }
                        dismiss()
                    }, including: page != nil && !selecting ? .all : .subviews)
                .onChange(of: mode) { _, _ in savedFraction = 0 }
                .onChange(of: filter.rawValue + String(byAddition)) { _, _ in
                    if let first = groups.first {
                        let target = layout.grouping(mode) == .flat ? first.photos.first?.id : first.id
                        if layout.compact { proxy.scrollTo(0, anchor: .top) }
                        else if let target { proxy.scrollTo(target, anchor: .top) }
                    }
                }
            }
        }
    }

    private func center(_ id: String, using proxy: ScrollViewProxy) {
        #if os(iOS)
        if zoom.compact, let index = projection.items.firstIndex(where: { $0.id == id }) {
            proxy.scrollTo(index / zoom.columns, anchor: .center)
            return
        }
        #endif
        proxy.scrollTo(id, anchor: .center)
    }

    @ViewBuilder private func timelineGrid(_ groups: [PhotoGroup], columns: [GridItem], layout: ThumbnailZoom,
                                           width: CGFloat, thumbnailSide: Int) -> some View {
        #if os(iOS)
        if layout.compact, let group = groups.first, width > 0 {
            let count = layout.columns
            let side = layout.side(in: width)
            let photos = group.photos
            LazyVStack(spacing: 0) {
                if selecting { groupHeader(group) }
                ForEach(0..<((photos.count + count - 1) / count), id: \.self) { row in
                    let start = row * count
                    let items = photos[start..<min(start + count, photos.count)]
                    DenseStrip(photos: items, side: side, selection: selecting ? selection : nil,
                               open: { openPhoto($0, in: group) }, select: selectPhoto)
                        .frame(height: side + ThumbnailZoom.gap)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(gridSpace)) } action: { frame in
                            for (slot, photo) in items.enumerated() {
                                thumbnails.frames[photo.id] = CGRect(x: frame.minX + CGFloat(slot) * (side + ThumbnailZoom.gap),
                                                                     y: frame.minY, width: side, height: side)
                            }
                        }
                        .onDisappear { for photo in items { thumbnails.frames[photo.id] = nil } }
                }
            }
            .id(DenseLayoutID(revision: library.snapshot.revision, columns: count, first: photos.first?.id))
        } else {
            regularGrid(groups, columns: columns, layout: layout, thumbnailSide: thumbnailSide)
        }
        #else
        regularGrid(groups, columns: columns, layout: layout, thumbnailSide: thumbnailSide)
        #endif
    }

    private struct DenseLayoutID: Hashable {
        let revision: UUID
        let columns: Int
        let first: String?
    }

    private func regularGrid(_ groups: [PhotoGroup], columns: [GridItem], layout: ThumbnailZoom, thumbnailSide: Int) -> some View {
        LazyVGrid(columns: columns, spacing: ThumbnailZoom.gap) {
            ForEach(groups) { group in
                Section {
                    ForEach(group.photos) { photo in
                        tile(photo, in: group, layout: layout, thumbnailSide: thumbnailSide)
                    }
                } header: {
                    if layout.grouping(mode) != .flat || selecting {
                        groupHeader(group).id(group.id)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var pageTitle: String {
        if selecting { return "已选择\(selection.count)项" }
        if let albumID {
            return library.snapshot.visibleAlbums.first { $0.localIdentifier == albumID }?.localizedTitle ?? "相册"
        }
        if page != nil { return scope.rawValue }
        return filter == .camera ? "相机照片" : "照片"
    }

    private func header(_ items: [Photo]) -> some View {
        HStack(spacing: 6) {
            if selecting {
                Button { selection.removeAll(); selecting = false } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }.accessibilityLabel("取消多选")
                Spacer()
                Button { selection.toggleGroup(items.map(\.id)) } label: {
                    Image(systemName: "checklist").frame(width: 44, height: 44)
                }.accessibilityLabel(selection.count == items.count ? "全不选" : "全选")
            } else if searching {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索海、猫或日期", text: $query).focused($focused).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .accessibilityLabel("清空搜索")
                    }
                }.padding(.horizontal, 12).frame(height: 40).background(.secondary.opacity(0.1), in: Capsule())
                Button("取消") { dismiss() }
            } else {
                Spacer()
                timelineMenus
            }
        }
        .buttonStyle(.plain).foregroundStyle(.primary).font(.system(size: 19))
        .padding(.horizontal, 12).frame(height: 48)
    }

    @ViewBuilder private var timelineMenus: some View {
        if library.loading { ProgressView().controlSize(.small) }
        Menu {
            Picker("排序", selection: $byAddition) {
                Text("按拍摄时间排序").tag(false)
                if #available(iOS 26, macOS 26, *) { Text("按添加时间排序").tag(true) }
            }.pickerStyle(.inline)
            if #unavailable(iOS 26, macOS 26) {
                Button("按添加时间排序（需 iOS 26）") {}.disabled(true)
            }
            Divider()
            Menu("视图") {
                Picker("视图", selection: $mode) {
                    ForEach(TimelineMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.inline)
            }
            if page == nil {
                Menu("筛选") {
                    Picker("筛选", selection: $filter) {
                        ForEach(TimelineFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.inline)
                }
            }
        } label: {
            Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
        }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize().accessibilityLabel("排序、视图和筛选")
        GalleryMore(open: openPage)
    }

    private func groupHeader(_ group: PhotoGroup) -> some View {
        let ids = selecting ? group.photos.map(\.id) : []
        return HStack {
            HStack(spacing: 9) {
                Text(group.title.isEmpty ? "全部" : group.title).fixedSize()
                if !group.albums.isEmpty {
                    Rectangle().frame(width: 1, height: 15).foregroundStyle(.secondary)
                    Text(group.albums.joined(separator: "，")).lineLimit(1)
                }
            }.font(.system(size: 16, weight: .medium)).frame(minHeight: 44)
            Spacer()
            if selecting {
                Button { selection.toggleGroup(ids) } label: {
                    Text(selection.isSuperset(of: ids) ? "取消" : "全选")
                        .font(.system(size: 13)).padding(.horizontal, 13).padding(.vertical, 7)
                        .background(.secondary.opacity(0.12), in: Capsule()).frame(minHeight: 44)
                }.buttonStyle(.plain)
            }
        }.padding(.horizontal, 25).frame(minHeight: 48)
    }

    private func openPhoto(_ photo: Photo, in group: PhotoGroup) {
        guard tapGuard.acceptsTap, motion.acceptsTap else { return }
        focused = false
        let items = selecting ? projection.items : group.photos
        if let index = items.firstIndex(where: { $0.id == photo.id }) {
            viewer.open(Run(ids: items.map(\.id), previewIndex: index), from: thumbnails,
                        selection: selecting ? $selection : nil)
        }
    }

    private func selectPhoto(_ photo: Photo) {
        guard tapGuard.acceptsTap, motion.acceptsTap else { return }
        focused = false
        if selecting { selection.toggleGroup([photo.id]); return }
        selection = [photo.id]
        feedback += 1
        selecting = true
    }

    private func tile(_ photo: Photo, in group: PhotoGroup, layout: ThumbnailZoom, thumbnailSide: Int) -> some View {
        BadgedTile(photo: photo,
                   selected: selecting ? selection.contains(photo.id) : nil, dense: layout.columns > 4,
                   compact: layout.compact, thumbnailSide: thumbnailSide)
            .modifier(TileInteraction(selecting: selecting, tap: { openPhoto(photo, in: group) },
                                      select: { selectPhoto(photo) }))
            .onGeometryChange(for: CGRect.self) { geometry in
                geometry.frame(in: .named(gridSpace))
            } action: { frame in
                thumbnails.frames[photo.id] = frame
            }
            .onDisappear { thumbnails.frames.removeValue(forKey: photo.id) }
            .accessibilityAddTraits(selection.contains(photo.id) ? [.isButton, .isSelected] : .isButton)
            .overlay(alignment: .bottomTrailing) {
                if selecting {
                    let side: CGFloat = layout.compact ? 17 : layout.columns > 4 ? 30 : 40
                    Button {
                        guard tapGuard.acceptsTap else { return }
                        withAnimation(animation) { selection.toggleGroup([photo.id]) }
                    } label: {
                        Color.clear.frame(width: side, height: side).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel(selection.contains(photo.id) ? "取消选择" : "选择")
                }
            }
    }

    private var selectionBar: some View {
        HStack(spacing: 0) {
            action("分享", icon: "square.and.arrow.up") { sharing = true }
            action("创作", icon: "wand.and.stars") { creating = true }
            action("添加到", icon: "plus.circle") { addToAlbum() }
            action("删除", icon: "trash") {
                let ids = Array(selection)
                Task {
                    guard await library.apply(ids, to: .delete) else { return }
                    selection.removeAll()
                    selecting = false
                }
            }.disabled(library.loading)
        }
        .disabled(selection.isEmpty).padding(.horizontal, 6)
        .floatingSurface().padding(.horizontal, 24).padding(.bottom, 3)
    }

    private func addToAlbum() {
        let valid = selection.filter { library.snapshot.byID[$0] != nil }
        guard !valid.isEmpty else { return }
        adding = AssetBatch(Array(valid))
    }

    private func action(_ title: String, icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 21, weight: .medium))
                Text(title).font(.system(size: 11, weight: .medium))
            }.frame(maxWidth: .infinity, minHeight: 54).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var tabs: some View {
        HStack(spacing: 12) {
            HStack(spacing: 0) {
                ForEach([false, true], id: \.self) { isAlbum in
                    let selected = isAlbum == albums
                    action(isAlbum ? "影集" : "照片", icon: isAlbum ? "sparkles.rectangle.stack" : "photo.fill") {
                        guard motion.acceptsTap, albums != isAlbum else { return }
                        motion.settle(on: isAlbum, selection: $albums, reduced: reduced)
                    }
                    .background {
                        if selected {
                            Capsule().fill(Color.primary.opacity(0.07))
                                .matchedGeometryEffect(id: "activeTab", in: tabSelection)
                        }
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(2).frame(width: 174).floatingSurface()
            Button {
                if motion.acceptsTap { openPage(.search) }
            } label: {
                Image(systemName: "magnifyingglass").font(.system(size: 22, weight: .medium))
                    .frame(width: 58, height: 58).contentShape(Circle())
            }.buttonStyle(.plain).floatingSurface().accessibilityLabel("搜索")
        }.padding(.bottom, 3)
    }
}

struct MoreIcon: View {
    var body: some View {
        Image(systemName: "ellipsis").rotationEffect(.degrees(90)).frame(width: 44, height: 44)
    }
}

extension View {
    func floatingSurface() -> some View {
        background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.45), lineWidth: 0.7))
            .shadow(color: .black.opacity(0.09), radius: 12, y: 4)
    }
}

extension Color {
    #if os(iOS)
    static let galleryCanvas = Color(uiColor: UIColor { traits in
        UIColor(white: traits.userInterfaceStyle == .dark ? 0.065 : 0.95, alpha: 1)
    })
    #else
    static let galleryCanvas = Color(white: 0.95)
    #endif
}

// Keep per-frame magnification local. Only a change in whole columns
// requires the timeline to rebuild sections and lay out visible cells.
private struct GridPinch: ViewModifier {
    let base: Double
    let layout: ThumbnailZoom
    let guardTap: PinchTapGuard
    let locations: ThumbnailLocations
    @Binding var intermediate: Double?
    let finish: (Double, String?) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    @GestureState private var active = false
    @State private var origin = UnitPoint.center
    @State private var target: String?
    @State private var requested: Double?
    @State private var lastLayout = 0.0

    func body(content: Content) -> some View {
        let raw = ThumbnailZoom(requested ?? layout.fraction)
        let scale = min(1.22, max(0.8, raw.fraction / layout.fraction)) * raw.overshoot
        content
            .scaleEffect(reduced ? 1 : scale, anchor: origin)
            .clipped()
            .contentShape(Rectangle())
            .simultaneousGesture(MagnifyGesture(minimumScaleDelta: 0.01)
                .updating($active) { _, state, _ in state = true }
                .onChanged { value in
                    let now = ProcessInfo.processInfo.systemUptime
                    if !guardTap.active {
                        origin = value.startAnchor
                        target = locations.nearest(to: value.startAnchor)
                        guardTap.active = true
                        lastLayout = now
                    }
                    let fraction = base * value.magnification
                    requested = fraction
                    let next = ThumbnailZoom(fraction).snapped
                    guard next.columns != layout.columns,
                          now - lastLayout >= (next.compact ? 0.14 : 0.08) else { return }
                    lastLayout = now
                    #if os(iOS)
                    ThumbnailLoader.shared.scrollingQuickly()
                    #endif
                    intermediate = next.fraction
                }
                .onEnded { end(base * $0.magnification) })
            .onChange(of: active) { _, moving in
                if !moving, let requested { end(requested) }
            }
    }

    private func end(_ value: Double) {
        guard guardTap.active else { return }
        guardTap.finish()
        let snapped = ThumbnailZoom(value).snapped
        // Avoid interpolating hundreds of individual tile frames in dense mode.
        let animate = !reduced && !layout.compact && !snapped.compact
        withAnimation(animate ? .snappy(duration: 0.2) : nil) {
            requested = nil
            intermediate = nil
            finish(snapped.fraction, target)
        }
        target = nil
    }
}

private struct DateScrubber: View {
    let groups: [PhotoGroup]
    let scroll: (String) -> Void
    @State private var progress = 0.0
    @GestureState private var drag: CGFloat = 0
    @State private var lastID: String?
    @State private var lastJump = 0.0

    private func jump(to index: Int, final: Bool) {
        let id = groups[index].id
        let now = ProcessInfo.processInfo.systemUptime
        guard id != lastID, final || now - lastJump >= 0.12 else { return }
        lastID = id
        lastJump = now
        scroll(id)
    }

    var body: some View {
        GeometryReader { geo in
            let travel = max(1, geo.size.height - 44)
            let position = min(1, max(0, progress + drag / travel))
            let index = Int((position * Double(groups.count - 1)).rounded())
            Image(systemName: "arrowtriangle.up.arrowtriangle.down.fill")
                .font(.system(size: 10)).frame(width: 16, height: 44)
                .background(.background, in: Capsule()).shadow(color: .black.opacity(0.12), radius: 4)
                .frame(width: 36, height: 44).contentShape(Rectangle())
                .overlay(alignment: .trailing) {
                    if drag != 0 {
                        Text(groups[index].id).font(.subheadline).fixedSize()
                            .padding(10).background(.regularMaterial, in: Capsule()).padding(.trailing, 40)
                    }
                }
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .updating($drag) { value, state, _ in state = value.translation.height }
                    .onChanged { value in
                        let p = min(1, max(0, progress + value.translation.height / travel))
                        jump(to: Int((p * Double(groups.count - 1)).rounded()), final: false)
                    }
                    .onEnded { value in
                        let p = min(1, max(0, progress + value.translation.height / travel))
                        progress = p
                        jump(to: Int((p * Double(groups.count - 1)).rounded()), final: true)
                        lastID = nil
                    })
                .accessibilityLabel("快速跳转日期")
                .accessibilityValue(groups[index].id)
                .accessibilityAdjustableAction { direction in
                    let next = min(groups.count - 1, max(0, index + (direction == .increment ? 1 : -1)))
                    progress = Double(next) / Double(groups.count - 1)
                    scroll(groups[next].id)
                }
                .offset(y: travel * position)
        }.frame(width: 36)
    }
}

// The button release can arrive after the magnification gesture has ended.
// Share one guard across all tiles, including cells recreated by a mode change.
private final class PinchTapGuard {
    var active = false
    private var deadline: TimeInterval = 0
    var acceptsTap: Bool { !active && ProcessInfo.processInfo.systemUptime >= deadline }
    func finish() {
        active = false
        deadline = ProcessInfo.processInfo.systemUptime + 0.32
    }
}

// Leave touch arbitration to Button and the parent ScrollView. A drag cancels
// the button press, so it also cancels the timer without waiting for a gesture.
private struct TileInteraction: ViewModifier {
    let selecting: Bool
    let tap: () -> Void
    let select: () -> Void
    @State private var handledHold = false

    func body(content: Content) -> some View {
        Button {
            if !handledHold { tap() }
            handledHold = false
        } label: {
            content.contentShape(Rectangle())
        }
        .buttonStyle(ThumbnailPressStyle(selecting: selecting, handledHold: $handledHold, select: select))
        .accessibilityAction(named: selecting ? "切换选择" : "选择") { select() }
    }
}

private struct ThumbnailPressStyle: ButtonStyle {
    let selecting: Bool
    @Binding var handledHold: Bool
    let select: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeBody(configuration: Configuration) -> some View {
        let held = configuration.isPressed && !selecting
        configuration.label
            .scaleEffect(held && !reduced ? 0.9 : 1)
            .animation(reduced ? nil : held ? .easeOut(duration: 0.16).delay(0.07) : .snappy(duration: 0.24), value: held)
            .contentShape(Rectangle())
            .onChange(of: configuration.isPressed) { _, down in
                if down { handledHold = false }
            }
            .task(id: held) {
                guard held else { return }
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                guard !Task.isCancelled else { return }
                // Suppress the button's release action after entering multi-select.
                handledHold = true
                select()
            }
    }
}

private struct PageHeader<Menus: View>: ViewModifier {
    let secondary: Bool
    let covered: Bool
    let searching: Bool
    @ViewBuilder var menus: () -> Menus
    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(secondary)
            .toolbar(secondary && !covered ? .visible : .hidden, for: .navigationBar)
            .toolbar {
                if secondary && !covered {
                    ToolbarItem(placement: .topBarLeading) { GalleryBackButton() }
                }
                if secondary && !covered && !searching {
                    ToolbarItemGroup(placement: .topBarTrailing) { menus() }
                }
            }
        #else
        content
        #endif
    }
}

// A recognized pan cancels its original touch. New touches are independent
// and can interact with the destination while the page finishes sliding.
@MainActor @Observable
private final class TabMotion {
    enum Phase { case idle, dragging }
    private(set) var phase = Phase.idle
    private(set) var drag: CGFloat = 0
    var acceptsTap: Bool { phase == .idle }
    var locked: Bool { phase != .idle }

    func update(_ dx: CGFloat, width: CGFloat, albums: Bool) {
        phase = .dragging
        drag = albums ? min(width, max(0, dx)) : max(-width, min(0, dx))
    }

    func settle(on target: Bool, selection: Binding<Bool>, reduced: Bool) {
        phase = .idle
        withAnimation(reduced ? nil : .easeOut(duration: 0.16)) {
            selection.wrappedValue = target
            drag = 0
        }
    }
}

private struct GalleryPager<Photos: View, Albums: View>: View {
    @Binding var albums: Bool
    let motion: TabMotion
    let enabled: Bool
    let photos: Photos
    let albumView: Albums
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var visible = false

    init(albums: Binding<Bool>, motion: TabMotion, enabled: Bool,
         @ViewBuilder photos: () -> Photos, @ViewBuilder albumView: () -> Albums) {
        _albums = albums
        self.motion = motion
        self.enabled = enabled
        self.photos = photos()
        self.albumView = albumView()
    }

    var body: some View {
        GeometryReader { bounds in
            let width = bounds.size.width
            let offset = (albums ? -width : 0) + (reduced ? 0 : motion.drag)
            HStack(spacing: 0) {
                photos.frame(width: width, height: bounds.size.height)
                    .contentShape(Rectangle()).allowsHitTesting(!albums).accessibilityHidden(albums)
                albumView.frame(width: width, height: bounds.size.height)
                    .contentShape(Rectangle()).allowsHitTesting(albums).accessibilityHidden(!albums)
            }
            .offset(x: offset)
            .frame(width: width, height: bounds.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .scrollDisabled(motion.locked)
            .disabled(motion.locked)
            #if os(iOS)
            .allowsHitTesting(!motion.locked)
            .background {
                PagerPan(enabled: enabled && visible, motion: motion, albums: $albums, reduced: reduced)
            }
            #else
            .simultaneousGesture(DragGesture(minimumDistance: 12)
                .onChanged { value in
                    guard enabled, abs(value.translation.width) > abs(value.translation.height) else { return }
                    motion.update(value.translation.width, width: width, albums: albums)
                }.onEnded { value in
                    guard motion.phase == .dragging else { return }
                    let direction = GallerySwipe.direction(value.translation, predicted: value.predictedEndTranslation)
                    motion.settle(on: direction == 0 ? albums : direction > 0, selection: $albums, reduced: reduced)
                }, including: enabled ? .all : .subviews)
            #endif
        }
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }
}

#if os(iOS)
// Observe touches above both vertical scroll views. The pan must fail early for
// vertical motion, and own the entire sequence once a horizontal swipe begins.
private struct PagerPan: UIViewRepresentable {
    let enabled: Bool
    let motion: TabMotion
    @Binding var albums: Bool
    let reduced: Bool

    final class Anchor: UIView, UIGestureRecognizerDelegate {
        var host: PagerPan?
        lazy var pan: UIPanGestureRecognizer = {
            let p = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
            p.delegate = self
            p.maximumNumberOfTouches = 1
            p.cancelsTouchesInView = true
            return p
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            pan.view?.removeGestureRecognizer(pan)
            window?.addGestureRecognizer(pan)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let host, host.enabled, host.motion.acceptsTap,
                  window != nil, bounds.contains(touch.location(in: self)) else { return false }
            return true
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === pan, let host, host.enabled, host.motion.acceptsTap else { return false }
            let delta = pan.translation(in: self)
            return GallerySwipe.startsHorizontal(delta == .zero ? pan.velocity(in: self) : delta)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard let scroll = other.view as? UIScrollView else { return false }
            return other === scroll.panGestureRecognizer
        }

        @objc private func handle(_ pan: UIPanGestureRecognizer) {
            guard let host else { return }
            let translation = pan.translation(in: self)
            switch pan.state {
            case .began, .changed:
                host.motion.update(translation.x, width: bounds.width, albums: host.albums)
            case .ended, .failed, .cancelled:
                guard host.motion.phase == .dragging else { return }
                let predicted = translation.x + pan.velocity(in: self).x * 0.18
                let target = GallerySwipe.destination(albums: host.albums, x: translation.x,
                                                      predictedX: predicted, cancelled: pan.state != .ended)
                host.motion.settle(on: target, selection: host.$albums, reduced: host.reduced)
            default: break
            }
        }
    }

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.isUserInteractionEnabled = false
        return anchor
    }
    func updateUIView(_ anchor: Anchor, context: Context) {
        anchor.host = self
        anchor.pan.isEnabled = enabled
    }
    static func dismantleUIView(_ anchor: Anchor, coordinator: ()) {
        anchor.pan.view?.removeGestureRecognizer(anchor.pan)
        anchor.host = nil
    }
}
#endif
