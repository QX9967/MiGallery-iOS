import SwiftUI
import Photos

struct AlbumHome: View {
    @EnvironmentObject private var library: Library
    @Environment(\.colorScheme) private var scheme
    let categories: [CategoryCard]
    let openScope: (Scope) -> Void
    let openAlbum: (String) -> Void
    let openPage: (GalleryPage) -> Void

    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var card: Color { scheme == .dark ? Color(white: 0.14) : .white }

    var body: some View {
        let snapshot = library.snapshot
        VStack(spacing: 0) {
            HStack {
                Spacer()
                GalleryMore(open: openPage)
            }.padding(.horizontal, 12).frame(height: 48)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    TimelineView(.everyMinute) { clock in
                        let day = PhotoDay(clock.date, calendar: Calendar(identifier: .gregorian))
                        banner(memories: snapshot.memories(on: day))
                    }
                    commonHeading
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 12), count: 2), spacing: 12) {
                        ForEach(categories.prefix(expanded ? categories.count : 4)) { card in
                            Button { openScope(card.id) } label: {
                                shortcut(card.id.rawValue, icon: card.id.icon, cover: card.cover, count: card.count)
                            }
                        }
                    }
                    Button { openPage(.allAlbums) } label: {
                        HStack {
                            Text("相册").font(.system(size: 19, weight: .medium))
                            Spacer()
                            Image(systemName: "chevron.right").font(.subheadline.bold())
                                .foregroundStyle(.secondary).frame(width: 44)
                        }
                        .padding(.leading, 7).frame(maxWidth: .infinity, minHeight: 52)
                        .padding(.top, 14).padding(.horizontal, 20).contentShape(Rectangle())
                    }
                    .padding(.horizontal, -20)
                    .accessibilityLabel("查看全部分类和相册")
                    .zIndex(1)
                    if snapshot.visibleAlbums.isEmpty {
                        Text(library.status == .limited ? "仅展示可访问的相册" : "选择照片后可通过“添加到”新建相册")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        LazyVGrid(columns: GridLayout.columns(3, gap: 12), spacing: 14) {
                            ForEach(snapshot.visibleAlbums, id: \.localIdentifier) { album in
                                let ids = snapshot.albumPhotos[album.localIdentifier] ?? []
                                Button { openAlbum(album.localIdentifier) } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        if let first = ids.first, let photo = snapshot.byID[first] {
                                            Color.clear.aspectRatio(1, contentMode: .fit)
                                                .overlay { Picture(photo: photo).id(photo.id) }
                                                .clipShape(RoundedRectangle(cornerRadius: 18)).allowsHitTesting(false)
                                        }
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(album.localizedTitle ?? "未命名相册").font(.subheadline).lineLimit(1)
                                            Text("\(ids.count)").font(.caption).foregroundStyle(.secondary)
                                        }.padding(.leading, 6).frame(maxWidth: .infinity, alignment: .leading)
                                    }.contentShape(Rectangle())
                                }
                            }
                        }
                    }
                    Text("更多").font(.system(size: 19, weight: .medium))
                        .accessibilityAddTraits(.isHeader)
                        .padding(.leading, 8).padding(.top, 26).padding(.bottom, 12)
                    Button { openPage(.recent) } label: {
                        HStack(spacing: 16) {
                            Image(systemName: "trash").font(.system(size: 18)).frame(width: 24)
                            Text("最近删除").font(.system(size: 16, weight: .medium))
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 16).frame(minHeight: 58)
                        .background(card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("最近删除")
                }.padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 110)
            }
            .buttonStyle(.plain).scrollIndicators(.hidden).refreshable { await library.refresh() }
        }
    }

    private func banner(memories: [Photo]) -> some View {
        Button { openPage(.memories) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("那年今日").font(.system(size: 17, weight: .medium))
                    Text(memories.isEmpty ? "往年今天没有照片" : "往年今天的 \(memories.count) 个瞬间")
                        .font(.system(size: 14)).foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if memories.isEmpty {
                    Image(systemName: "calendar").font(.title2).foregroundStyle(.blue)
                        .frame(width: 54, height: 54).background(.blue.opacity(0.09), in: Circle())
                } else {
                    HStack(spacing: 1) {
                        if let first = memories.first { Picture(photo: first).id(first.id) }
                        if memories.count > 1 {
                            VStack(spacing: 1) {
                                ForEach(memories.dropFirst().prefix(2)) { photo in Picture(photo: photo) }
                            }.frame(width: 35)
                        }
                    }.frame(width: 104, height: 70).clipShape(RoundedRectangle(cornerRadius: 12))
                }
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
            }
            .padding(16).background(card, in: RoundedRectangle(cornerRadius: 18))
            .shadow(color: .black.opacity(0.045), radius: 12, y: 6)
        }.accessibilityLabel("那年今日").accessibilityValue("\(memories.count) 项")
    }

    private var commonHeading: some View {
        HStack {
            Text("常用").font(.system(size: 19, weight: .medium)).accessibilityAddTraits(.isHeader)
            Spacer()
            Button {
                withAnimation(reduced ? nil : .easeInOut(duration: 0.2)) { expanded.toggle() }
            } label: {
                Image(systemName: "chevron.right").font(.subheadline.bold()).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel(expanded ? "收起常用" : "展开常用")
        }.padding(.leading, 7).frame(minHeight: 48).padding(.top, 12)
    }

    private func shortcut(_ title: String, icon: String, cover: Photo?, count: Int) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Color.secondary.opacity(0.09)
                if let cover { Picture(photo: cover).id(cover.id) }
                else { Image(systemName: icon).foregroundStyle(.secondary) }
            }.frame(width: 54, height: 54).clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 14, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                HStack(spacing: 4) {
                    Image(systemName: icon).font(.system(size: 11))
                    Text("\(count)").lineLimit(1).minimumScaleFactor(0.7)
                }.font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(6).background(card, in: RoundedRectangle(cornerRadius: 16)).contentShape(Rectangle())
    }
}

struct AllAlbums: View {
    @EnvironmentObject private var library: Library
    let open: (GalleryPage) -> Void

    var body: some View {
        let snapshot = library.snapshot
        List {
            Section("媒体类型") {
                ForEach(snapshot.categories) { card in
                    let category = card.id
                    Button { open(.category(category)) } label: {
                        HStack {
                            Label(category.rawValue, systemImage: category.icon)
                            Spacer()
                            Text("\(card.count)").foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }.frame(minHeight: 36).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            if !snapshot.visibleAlbums.isEmpty {
                Section("我的相册") {
                    ForEach(snapshot.visibleAlbums, id: \.localIdentifier) { album in
                        let ids = snapshot.albumPhotos[album.localIdentifier] ?? []
                        Button { open(.album(album.localIdentifier)) } label: {
                            HStack(spacing: 12) {
                                if let id = ids.first, let photo = snapshot.byID[id] {
                                    Picture(photo: photo).id(id).frame(width: 50, height: 50)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                                Text(album.localizedTitle ?? "未命名相册")
                                Spacer()
                                Text("\(ids.count)").foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
        }.navigationTitle("全部相册").swipeBackOnSpace().galleryBackButton()
    }
}

// Keep date paging separate from photo paging. A day without matches stays empty.
struct MemoryPage: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var viewer: PreviewPresenter
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var locations = ThumbnailLocations()
    @State private var offset = 0
    @State private var forward = true
    private let calendar = Calendar(identifier: .gregorian)

    var body: some View {
        TimelineView(.everyMinute) { clock in
            let today = calendar.startOfDay(for: clock.date)
            let target = calendar.date(byAdding: .day, value: offset, to: today) ?? today
            let date = PhotoDay(target, calendar: calendar)
            let photos = library.snapshot.memories(on: date, before: calendar.component(.year, from: today))
            VStack(spacing: 0) {
                HStack(spacing: 18) {
                    arrow(-1)
                    VStack(spacing: 3) {
                        Text("\(date.month)月\(date.day)日").font(.title2.weight(.semibold))
                        Text(offset == 0 ? "历年今天" : offset == -1 ? "历年昨天" : offset == 1 ? "历年明天" : "历年这一天")
                            .font(.caption).foregroundStyle(.secondary)
                    }.frame(minWidth: 114)
                    arrow(1)
                }.padding(.vertical, 12)
                ZStack {
                    content(photos)
                        .id(date.monthDay)
                        .transition(reduced ? .identity : .asymmetric(
                            insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                            removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
                }.frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
            }
            .background(Color.galleryCanvas)
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance: 18).onEnded { value in
                let direction = GallerySwipe.direction(value.translation, predicted: value.predictedEndTranslation)
                if direction != 0 && viewer.run == nil { move(direction) }
            })
        }
        .navigationTitle("那年今日")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .galleryBackButton()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("今天") { move(-offset) }.disabled(offset == 0)
            }
        }
    }

    private func arrow(_ step: Int) -> some View {
        Button { move(step) } label: {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                .font(.body.weight(.semibold)).frame(width: 36, height: 36)
                .background(.background, in: Circle()).frame(width: 44, height: 44)
        }.buttonStyle(.plain).accessibilityLabel(step < 0 ? "前一天" : "后一天")
    }

    private func move(_ step: Int) {
        forward = step > 0
        withAnimation(reduced ? nil : .easeOut(duration: 0.22)) { offset += step }
    }

    @ViewBuilder private func content(_ photos: [Photo]) -> some View {
        if photos.isEmpty {
            EmptyState(icon: "calendar", title: "往年这一天没有照片", detail: "左右滑动，看看其他日期")
        } else {
            let years = Dictionary(grouping: photos) { $0.day?.year ?? 0 }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(years.keys.sorted(by: >), id: \.self) { year in
                        let items = years[year] ?? []
                        HStack(alignment: .firstTextBaseline) {
                            Text(String(year) + "年").font(.title3.weight(.semibold))
                            Spacer()
                            Text("\(items.count) 项").font(.subheadline).foregroundStyle(.secondary)
                        }.padding(.top, 12)
                        LazyVGrid(columns: GridLayout.columns(3, gap: 4), spacing: 4) {
                            ForEach(items) { photo in
                                Button {
                                    guard let index = photos.firstIndex(where: { $0.id == photo.id }) else { return }
                                    viewer.open(Run(ids: photos.map(\.id), previewIndex: index, memory: true), from: locations)
                                } label: {
                                    BadgedTile(photo: photo, thumbnailSide: 420)
                                        .clipShape(RoundedRectangle(cornerRadius: 9))
                                        .thumbnailPosition(photo.id)
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }.padding(.horizontal, 16).padding(.bottom, 24)
            }
            .onPreferenceChange(ThumbnailRects.self) { locations.frames = $0 }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { locations.viewport = $0 }
        }
    }
}
