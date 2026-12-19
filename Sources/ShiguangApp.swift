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
            Gallery().environmentObject(library).tint(.blue)
                .task { await library.refresh() }
                .onChange(of: phase) { _, next in
                    if next == .active { Task { await library.refresh() } }
                    if next == .background { library.persist() }
                }
        }
    }
}

enum Scope: String, CaseIterable {
    case all = "全部照片", favorites = "收藏", screenshots = "截屏录屏", videos = "视频", unseen = "未筛"
    var icon: String {
        switch self {
        case .all: return "photo.on.rectangle"
        case .unseen: return "rectangle.stack"
        case .screenshots: return "viewfinder"
        case .favorites: return "heart.fill"
        case .videos: return "video.fill"
        }
    }
}

struct Run: Identifiable {
    let id = UUID()
    let ids: [String]
    var previewIndex: Int? = nil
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
    @State private var scope = Scope.all
    @State private var albums = false
    @State private var albumID: String?
    @State private var searching = false
    @State private var query = ""
    @FocusState private var focused: Bool
    @AppStorage("timelineMode") private var mode = TimelineMode.day
    @State private var selecting = false
    @State private var selection = Set<String>()
    @State private var run: Run?
    @State private var review: Mark?

    var body: some View {
        Group {
            if !library.allowed { welcome }
            else if library.loading && library.snapshot.photos.isEmpty { ProgressView("正在读取图库") }
            else { gallery }
        }
        .animation(reduced ? nil : .easeInOut(duration: 0.18), value: selecting)
        .sheet(item: $review) { mark in Review(mark: mark) }
        #if os(iOS)
        .fullScreenCover(item: $run) { PhotoBrowser(run: $0) }
        #else
        .sheet(item: $run) { PhotoBrowser(run: $0) }
        #endif
        .onChange(of: library.status) { _, _ in
            albumID = nil
            selection.removeAll()
            selecting = false
            run = nil
            review = nil
        }
        .alert("整理提示", isPresented: Binding(get: { review == nil && library.message != nil },
                                             set: { if !$0 { library.message = nil } })) {
            Button("知道了") { library.message = nil }
        } message: { Text(library.message ?? "") }
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            EmptyState(icon: "photo.stack", title: "拾光 · 整理照片",
                       detail: "请选择允许访问的照片和视频。滑动只会标记，确认后才会修改图库。整理记录保存在本机。")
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
    private var albumHome: Bool { albums && albumID == nil }
    private var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func photos(in category: Scope) -> [Photo] {
        let all = library.snapshot.photos
        switch category {
        case .all: return all
        case .screenshots: return all.filter(\.screenshot)
        case .favorites: return all.filter(\.favorite)
        case .videos: return all.filter(\.video)
        case .unseen: return all.filter { library.choices[$0.id] == nil }
        }
    }

    private var filtered: [Photo] {
        let photos = albumID.map { (library.snapshot.albumPhotos[$0] ?? []).compactMap { library.snapshot.byID[$0] } }
            ?? photos(in: scope)
        let term = searchTerm
        guard !term.isEmpty else { return photos }
        return photos.filter { photo in
            photo.day?.matches(term) == true || (photo.favorite && "收藏".contains(term))
                || (photo.video && "视频".contains(term)) || (photo.screenshot && "截屏录屏".contains(term))
                || (library.choices[photo.id]?.rawValue ?? "未筛").contains(term)
        }
    }

    private func sections(_ items: [Photo]) -> [PhotoGroup] {
        var result = [PhotoGroup]()
        let calendar = Calendar(identifier: .gregorian)
        let today = PhotoDay(Date(), calendar: calendar)
        for photo in items {
            let title = mode == .flat ? "" : photo.day?.title(mode) ?? "日期未知"
            if result.last?.id != title {
                var label = title
                if mode == .day, let date = photo.day, date.year == today.year {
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

    private func closeSearch() {
        focused = false
        query = ""
        searching = false
    }

    private func showAlbums(_ show: Bool) {
        closeSearch()
        albumID = nil
        albums = show
    }

    private var gallery: some View {
        ZStack(alignment: .bottom) {
            if albumHome {
                AlbumHome(categories: Scope.allCases.map { ($0, photos(in: $0)) },
                          openScope: { scope = $0; showAlbums(false) },
                          openAlbum: { albumID = $0 },
                          openRun: { run = $0 }, review: { review = $0 })
            } else {
                timeline
            }
            if selecting { selectionBar }
            else if albumID == nil && !searching { tabs }
        }
        .background(Color.galleryCanvas.ignoresSafeArea())
        .onChange(of: library.loading) { _, _ in
            selection.formIntersection(library.snapshot.byID.keys)
        }
    }

    private var timeline: some View {
        let items = filtered
        let groups = sections(items)
        return VStack(spacing: 0) {
            header(items)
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
                    if items.isEmpty {
                        EmptyState(icon: "photo.on.rectangle", title: searching ? "没有匹配的照片" : "暂无照片",
                                   detail: searching ? "试试日期、截屏或收藏。" : "切换分类或下拉刷新图库。")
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
                    if !items.isEmpty {
                        Text("\(items.count) 项").font(.footnote).foregroundStyle(.secondary).padding().padding(.bottom, 80)
                    }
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
                .onChange(of: scope) { _, _ in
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
        return scope == .all ? "照片" : scope.rawValue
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
                    TextField("日期、视频、截屏、收藏或标记", text: $query).focused($focused).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .accessibilityLabel("清空搜索")
                    }
                }.padding(.horizontal, 12).frame(height: 40).background(.secondary.opacity(0.1), in: Capsule())
                Button("取消", action: closeSearch)
            } else {
                if albumID != nil {
                    Button { showAlbums(true) } label: {
                        Image(systemName: "chevron.left").frame(width: 44, height: 44)
                    }.accessibilityLabel("返回影集")
                }
                Spacer()
                if library.loading { ProgressView().controlSize(.small) }
                Menu {
                    if albumID == nil {
                        ForEach(Scope.allCases, id: \.self) { category in
                            Button { scope = category } label: {
                                Label(category.rawValue, systemImage: scope == category ? "checkmark" : category.icon)
                            }
                        }
                        Divider()
                    }
                    ForEach(TimelineMode.allCases, id: \.self) { option in
                        Button { withAnimation(animation) { mode = option } } label: {
                            Label(option.rawValue, systemImage: mode == option ? "checkmark" : "square.grid.3x3")
                        }
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
                }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize().accessibilityLabel("筛选与视图")
                Menu {
                    Button { run = Run(ids: items.map(\.id)) } label: { Label("开始筛图", systemImage: "rectangle.stack") }
                        .disabled(items.isEmpty)
                    Button { selecting = true } label: { Label("多选", systemImage: "checkmark.circle") }
                        .disabled(items.isEmpty)
                    Divider()
                    Button("待归类") { review = .collect }
                    Button("待删除") { review = .discard }
                } label: { MoreIcon() }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize().accessibilityLabel("更多")
            }
        }
        .buttonStyle(.plain).foregroundStyle(.primary).font(.system(size: 19))
        .padding(.horizontal, 12).frame(height: 48)
    }

    private func groupHeader(_ group: PhotoGroup) -> some View {
        let ids = group.photos.map(\.id)
        return HStack {
            Button {
                if selecting { selection.toggleGroup(ids) }
                else { run = Run(ids: ids) }
            } label: {
                HStack(spacing: 9) {
                    Text(group.title.isEmpty ? "全部" : group.title).fixedSize()
                    if !group.albums.isEmpty {
                        Rectangle().frame(width: 1, height: 15).foregroundStyle(.secondary)
                        Text(group.albums.joined(separator: "，")).lineLimit(1)
                    }
                }.font(.system(size: 16, weight: .medium)).frame(minHeight: 44)
            }.buttonStyle(.plain).accessibilityHint(selecting ? "切换整组选择" : "筛选这一组")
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
        BadgedTile(photo: photo, mark: library.choices[photo.id],
                   selected: selecting ? selection.contains(photo.id) : nil, dense: mode.columns > 4)
            .onTapGesture {
                if selecting { selection.toggleGroup([photo.id]) }
                else if let index = group.photos.firstIndex(where: { $0.id == photo.id }) {
                    run = Run(ids: group.photos.map(\.id), previewIndex: index)
                }
            }
            .onLongPressGesture {
                guard !selecting else { return }
                focused = false
                selection = [photo.id]
                selecting = true
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(photo.date + " " + (library.choices[photo.id]?.rawValue ?? "未筛"))
            .accessibilityAddTraits(selection.contains(photo.id) ? [.isButton, .isSelected] : .isButton)
    }

    private var selectionBar: some View {
        HStack(spacing: 0) {
            action("保留", icon: "checkmark.circle") { batch(.keep) }
            action("筛图", icon: "rectangle.stack") {
                let ids = filtered.filter { selection.contains($0.id) }.map(\.id)
                guard !ids.isEmpty else { return }
                selection.removeAll()
                selecting = false
                run = Run(ids: ids)
            }
            action("添加到", icon: "plus.circle") { batch(.collect) }
            action("删除", icon: "trash") { batch(.discard) }
        }
        .disabled(selection.isEmpty).padding(.horizontal, 6)
        .floatingSurface().padding(.horizontal, 24).padding(.bottom, 3)
    }

    private func batch(_ mark: Mark) {
        let valid = selection.filter { library.snapshot.byID[$0] != nil }
        guard !valid.isEmpty else { return }
        library.choices.set(Array(valid), to: mark)
        selecting = false
        selection.removeAll()
        if mark != .keep { review = mark }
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
                        withAnimation(animation) { showAlbums(isAlbum) }
                    }
                    .background(selected ? Color.primary.opacity(0.07) : .clear, in: Capsule())
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(2).frame(width: 174).floatingSurface()
            Button {
                showAlbums(false)
                scope = .all
                searching = true
                focused = true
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
