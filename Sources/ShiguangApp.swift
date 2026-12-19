import SwiftUI
import Photos
#if os(iOS)
import UIKit
#endif

@main
struct ShiguangApp: App {
    @StateObject private var library = Library()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            GalleryFlow().environmentObject(library).tint(.blue)
                .task { await library.refresh() }
                .onChange(of: phase) { _, next in
                    if next == .active { Task { await library.refresh() } }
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
    @Environment(\.dismiss) private var dismiss
    @State private var byAddition = false
    @State private var filter = TimelineFilter.all
    @State private var cameraIDs: Set<String>?
    @State private var creating = false
    @State private var sharing = false
    @State private var hitMap = TileHitMap()
    @Namespace private var gridSpace
    private var scope: Scope { if case .category(let value) = page { return value }; return .all }
    private var albumID: String? { if case .album(let id) = page { return id }; return nil }
    private var searching: Bool { page == .search }
    @Namespace private var tabSelection
    @State private var albums = false
    @State private var query = ""
    @State private var scenes = SceneResults()
    @State private var indexedTerm = ""
    @State private var deletion: AssetBatch?
    @State private var feedback = 0
    @Environment(\.scenePhase) private var phase
    @FocusState private var focused: Bool
    @AppStorage("timelineMode") private var mode = TimelineMode.day
    @State private var selecting = false
    @State private var selection = Set<String>()
    @EnvironmentObject private var viewer: PreviewPresenter
    @State private var thumbnails = ThumbnailLocations()
    @State private var memories = ThumbnailLocations()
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
        .swipeBackOnSpace(enabled: page != nil && run == nil && !library.saving, excluding: thumbnails)
        .edgeBack(enabled: page != nil && selecting && run == nil && !library.saving) {
            selection.removeAll()
            selecting = false
            dismiss()
        }
        .allowsHitTesting(run == nil && !library.saving)
        .accessibilityHidden(run != nil)
        .modifier(ConfirmDelete(batch: $deletion) { _ in
            selection.removeAll()
            selecting = false
        })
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
            creating = false
            sharing = false
            deletion = nil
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

    private func sections(_ items: [Photo]) -> [PhotoGroup] {
        var result = [PhotoGroup]()
        let calendar = Calendar(identifier: .gregorian)
        let today = PhotoDay(Date(), calendar: calendar)
        for photo in items {
            let date = byAddition ? photo.addedDay : photo.day
            let title = mode == .flat ? "" : date?.title(mode) ?? "日期未知"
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
                GalleryPager(albums: $albums, enabled: !selecting && run == nil) {
                    timeline
                } albumView: {
                    AlbumHome(categories: library.snapshot.categories,
                              openScope: { openPage(.category($0)) },
                              openAlbum: { openPage(.album($0)) },
                              openRun: { viewer.open($0, from: memories) }, thumbnails: memories, openPage: openPage)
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
        let items = filtered
        let groups = sections(items)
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
                    LazyVStack(spacing: 0) {
                        ForEach(groups) { group in
                            if mode != .flat || selecting { groupHeader(group) }
                            LazyVGrid(columns: GridLayout.columns(mode.columns, gap: 1.5), spacing: 1.5) {
                                ForEach(group.photos) { photo in
                                    tile(photo, in: group)
                                }
                            }
                        }
                    }
                    .coordinateSpace(name: gridSpace)
                    .onPreferenceChange(TileFrames.self) { frames in
                        hitMap.frames = frames
                    }
                    #if os(iOS)
                    .background {
                        if selecting && run == nil {
                            SweepHost(hitMap: hitMap, selection: $selection, reserveEdge: page != nil)
                        }
                    }
                    #endif
                    if !items.isEmpty {
                        Text("\(items.count) 项").font(.footnote).foregroundStyle(.secondary).padding().padding(.bottom, 80)
                    }
                }
                .onPreferenceChange(ThumbnailRects.self) { thumbnails.frames = $0 }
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
                    withTransaction(transaction) { proxy.scrollTo(id, anchor: .center) }
                }
                .overlay(alignment: .trailing) {
                    if groups.count > 5 && !selecting {
                        DateScrubber(groups: groups) { id in proxy.scrollTo(id, anchor: .top) }
                            .id(mode).padding(.top, 90).padding(.bottom, 86)
                    }
                }
                .ignoresSafeArea(edges: .bottom)
                .scrollDismissesKeyboard(.immediately)
                .scrollIndicators(.hidden)
                .refreshable { await library.refresh() }
                .simultaneousGesture(MagnifyGesture().onEnded { gesture in
                    let next = mode.scaled(by: gesture.magnification)
                    guard next != mode else { return }
                    withAnimation(animation) { mode = next }
                })
                .onChange(of: filter.rawValue + String(byAddition)) { _, _ in
                    if let first = groups.first { proxy.scrollTo(first.id, anchor: .top) }
                }
            }
        }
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
        let ids = group.photos.map(\.id)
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

    private func tile(_ photo: Photo, in group: PhotoGroup) -> some View {
        BadgedTile(photo: photo,
                   selected: selecting ? selection.contains(photo.id) : nil, dense: mode.columns > 4)
            .modifier(TileInteraction(selecting: selecting, tap: {
                focused = false
                let items = selecting ? filtered : group.photos
                if let index = items.firstIndex(where: { $0.id == photo.id }) {
                    viewer.open(Run(ids: items.map(\.id), previewIndex: index), from: thumbnails,
                                selection: selecting ? $selection : nil)
                }
            }, select: {
                focused = false
                if selecting { selection.toggleGroup([photo.id]); return }
                selection = [photo.id]
                feedback += 1
                selecting = true
            }))
            .background {
                if selecting {
                    GeometryReader { geometry in
                        Color.clear.preference(key: TileFrames.self, value: [photo.id: geometry.frame(in: .named(gridSpace))])
                    }
                }
            }
            .thumbnailPosition(photo.id)
            .accessibilityLabel(photo.date)
            .accessibilityAddTraits(selection.contains(photo.id) ? [.isButton, .isSelected] : .isButton)
            .overlay(alignment: .bottomTrailing) {
                if selecting {
                    let side: CGFloat = mode.columns > 4 ? 30 : 40
                    Button {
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
            action("删除", icon: "trash") { deletion = AssetBatch(Array(selection)) }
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
                        withAnimation(animation) { albums = isAlbum }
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
                openPage(.search)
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

private struct DateScrubber: View {
    let groups: [PhotoGroup]
    let scroll: (String) -> Void
    @State private var progress = 0.0
    @GestureState private var drag: CGFloat = 0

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
                        scroll(groups[Int((p * Double(groups.count - 1)).rounded())].id)
                    }
                    .onEnded { value in progress = min(1, max(0, progress + value.translation.height / travel)) })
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
            .toolbar(secondary && !covered ? .visible : .hidden, for: .navigationBar)
            .toolbar {
                if secondary && !covered && !searching {
                    ToolbarItemGroup(placement: .topBarTrailing) { menus() }
                }
            }
        #else
        content
        #endif
    }
}

// Both scroll views stay mounted, so a tab change preserves the user's position.
private struct GalleryPager<Photos: View, Albums: View>: View {
    @Binding var albums: Bool
    let enabled: Bool
    let photos: Photos
    let albumView: Albums
    @Environment(\.accessibilityReduceMotion) private var reduced
    @GestureState private var drag: CGFloat = 0

    init(albums: Binding<Bool>, enabled: Bool, @ViewBuilder photos: () -> Photos, @ViewBuilder albumView: () -> Albums) {
        _albums = albums
        self.enabled = enabled
        self.photos = photos()
        self.albumView = albumView()
    }

    var body: some View {
        GeometryReader { bounds in
            let width = bounds.size.width
            let offset = (albums ? -width : 0) + (enabled && !reduced ? drag : 0)
            HStack(spacing: 0) {
                photos.frame(width: width, height: bounds.size.height)
                    .allowsHitTesting(!albums).accessibilityHidden(albums)
                albumView.frame(width: width, height: bounds.size.height)
                    .allowsHitTesting(albums).accessibilityHidden(!albums)
            }
            .offset(x: offset)
            .animation(reduced || drag != 0 ? nil : .snappy(duration: 0.25), value: offset)
            .frame(width: width, height: bounds.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance: 16, coordinateSpace: .local)
                .updating($drag) { value, state, _ in
                    let v = value.translation
                    guard enabled, abs(v.width) > abs(v.height) * 1.5 else { return }
                    state = albums ? min(width, max(0, v.width)) : max(-width, min(0, v.width))
                }.onEnded { value in
                    guard enabled else { return }
                    let direction = GallerySwipe.direction(value.translation, predicted: value.predictedEndTranslation)
                    if direction != 0 { albums = direction > 0 }
                }, including: enabled ? .all : .subviews)
        }
    }
}
