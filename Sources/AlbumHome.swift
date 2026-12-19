import SwiftUI
import Photos

struct AlbumHome: View {
    @EnvironmentObject private var library: Library
    @Environment(\.colorScheme) private var scheme
    let categories: [CategoryCard]
    let openScope: (Scope) -> Void
    let openAlbum: (String) -> Void
    let openRun: (Run) -> Void
    let thumbnails: ThumbnailLocations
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
                    if !snapshot.photos.isEmpty {
                        banner(memories: snapshot.memories)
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
            .onPreferenceChange(ThumbnailRects.self) { thumbnails.frames = $0 }
            .buttonStyle(.plain).scrollIndicators(.hidden).refreshable { await library.refresh() }
        }
    }

    private func banner(memories: [Photo]) -> some View {
        let items = memories.isEmpty ? Array(library.snapshot.photos.prefix(12)) : memories
        return Button { openRun(Run(ids: items.map(\.id), previewIndex: 0, memory: true)) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("那年今日").font(.system(size: 17, weight: .medium))
                    Text(memories.isEmpty ? "暂无回忆，为你推荐最近的照片" : "往年今天的 \(memories.count) 个瞬间")
                        .font(.system(size: 14)).foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                HStack(spacing: 1) {
                    if let first = items.first { Picture(photo: first).id(first.id).thumbnailPosition(first.id) }
                    if items.count > 1 {
                        VStack(spacing: 1) {
                            ForEach(items.dropFirst().prefix(2)) { photo in Picture(photo: photo).thumbnailPosition(photo.id) }
                        }.frame(width: 35)
                    }
                }.frame(width: 104, height: 70).clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .padding(16).background(card, in: RoundedRectangle(cornerRadius: 18))
            .shadow(color: .black.opacity(0.045), radius: 12, y: 6)
        }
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
        }.navigationTitle("全部相册").swipeBackOnSpace()
    }
}
