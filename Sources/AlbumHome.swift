import SwiftUI
import Photos

struct AlbumHome: View {
    @EnvironmentObject private var library: Library
    @Environment(\.colorScheme) private var scheme
    let categories: [(Scope, [Photo])]
    let openScope: (Scope) -> Void
    let openAlbum: (String) -> Void
    let openRun: (Run) -> Void
    let review: (Mark) -> Void

    @State private var expanded = false
    @State private var listMode = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var card: Color { scheme == .dark ? Color(white: 0.14) : .white }

    var body: some View {
        let snapshot = library.snapshot
        let today = PhotoDay(Date(), calendar: Calendar(identifier: .gregorian))
        let memories = snapshot.photos.filter { $0.day?.isAnniversary(of: today) == true }
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Menu {
                    Button("未筛") { openScope(.unseen) }
                    Button("待归类") { review(.collect) }
                    Button("待删除") { review(.discard) }
                    Button("刷新") { Task { await library.refresh() } }
                } label: { MoreIcon() }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize().foregroundStyle(.primary).accessibilityLabel("更多")
            }.padding(.horizontal, 12).frame(height: 48)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !snapshot.photos.isEmpty {
                        banner(memories: memories)
                    }
                    heading("常用", expanded: expanded) { expanded.toggle() }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 12), count: 2), spacing: 12) {
                        ForEach(categories.prefix(expanded ? categories.count : 4), id: \.0) { scope, photos in
                            Button { openScope(scope) } label: {
                                shortcut(scope.rawValue, icon: scope.icon, cover: photos.first, count: photos.count)
                            }
                        }
                        ForEach([Mark.collect, .discard]) { mark in
                            let photos = snapshot.photos.filter { library.choices[$0.id] == mark }
                            if expanded || !photos.isEmpty {
                                Button { review(mark) } label: {
                                    shortcut(mark == .collect ? "待归类" : mark.rawValue,
                                             icon: mark.icon, cover: photos.first, count: photos.count)
                                }
                            }
                        }
                    }
                    if snapshot.visibleAlbums.isEmpty {
                        Text("相册").font(.system(size: 19, weight: .medium)).padding(.top, 32).padding(.bottom, 12)
                        Text(library.status == .limited ? "仅展示可访问的相册" : "归类时可以新建相册")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        heading("相册", expanded: listMode) { listMode.toggle() }.padding(.top, 9)
                        LazyVGrid(columns: GridLayout.columns(listMode ? 1 : 3, gap: 12), spacing: 14) {
                            ForEach(snapshot.visibleAlbums, id: \.localIdentifier) { album in
                                let ids = snapshot.albumPhotos[album.localIdentifier] ?? []
                                Button { openAlbum(album.localIdentifier) } label: {
                                    let layout = listMode ? AnyLayout(HStackLayout(spacing: 12))
                                        : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                    layout {
                                        if let first = ids.first, let photo = snapshot.byID[first] {
                                            Color.clear.aspectRatio(1, contentMode: .fit)
                                                .overlay { Picture(photo: photo).id(photo.id) }
                                                .frame(width: listMode ? 56 : nil)
                                                .clipShape(RoundedRectangle(cornerRadius: listMode ? 10 : 18))
                                        }
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(album.localizedTitle ?? "未命名相册").font(.subheadline).lineLimit(1)
                                            Text("\(ids.count)").font(.caption).foregroundStyle(.secondary)
                                        }.padding(.leading, 6).frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                        }
                    }
                }.padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 110)
            }
            .buttonStyle(.plain).scrollIndicators(.hidden).refreshable { await library.refresh() }
        }
    }

    private func banner(memories: [Photo]) -> some View {
        let items = memories.isEmpty ? Array(library.snapshot.photos.prefix(12)) : memories
        return Button { openRun(Run(ids: items.map(\.id), previewIndex: 0)) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("那年今日").font(.system(size: 17, weight: .medium))
                    Text(memories.isEmpty ? "暂无回忆，为你推荐最近的照片" : "往年今天的 \(memories.count) 个瞬间")
                        .font(.system(size: 14)).foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                HStack(spacing: 1) {
                    if let first = items.first { Picture(photo: first).id(first.id) }
                    if items.count > 1 {
                        VStack(spacing: 1) {
                            ForEach(items.dropFirst().prefix(2)) { photo in Picture(photo: photo) }
                        }.frame(width: 35)
                    }
                }.frame(width: 104, height: 70).clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .padding(16).background(card, in: RoundedRectangle(cornerRadius: 18))
            .shadow(color: .black.opacity(0.045), radius: 12, y: 6)
        }
    }

    private func heading(_ title: String, expanded: Bool, toggle: @escaping () -> Void) -> some View {
        Button {
            withAnimation(reduced ? nil : .easeInOut(duration: 0.2), toggle)
        } label: {
            HStack {
                Text(title).font(.system(size: 19, weight: .medium))
                Spacer()
                Image(systemName: "chevron.right").font(.subheadline.bold()).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
            }.padding(.horizontal, 7).frame(minHeight: 48).contentShape(Rectangle())
        }.padding(.top, 12)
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
        .padding(6).background(card, in: RoundedRectangle(cornerRadius: 16))
    }
}
