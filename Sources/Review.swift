import SwiftUI
import Photos

struct Review: View {
    let mark: Mark
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: Photo?
    @State private var albumName = ""
    @State private var confirm = false
    @State private var batch: [String] = []
    @State private var working = false
    @State private var clear = false
    private var items: [Photo] { library.snapshot.photos.filter { library.choices[$0.id] == mark } }
    private var name: String { albumName.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func submit(_ target: Destination, ids: [String]) {
        guard !working else { return }
        working = true
        Task {
            let ok = await library.apply(ids, to: target)
            working = false
            if ok { dismiss() }
        }
    }

    var body: some View {
        let photos = items
        let ids = photos.map(\.id)
        VStack(spacing: 0) {
            HStack {
                Button("返回") { dismiss() }.frame(minHeight: 44)
                Spacer()
                Text("\(mark.rawValue) · \(ids.count)").font(.headline)
                Spacer()
                Button("清空") { clear = true }.frame(minHeight: 44).disabled(ids.isEmpty)
            }.padding()
            if photos.isEmpty {
                Spacer()
                EmptyState(icon: mark.icon, title: "列表已空", detail: "返回图库继续筛选照片。")
                Spacer()
            } else {
                Text("点照片看大图，点减号移出列表").font(.footnote).foregroundStyle(.secondary).padding(.bottom, 12)
                ScrollView {
                    LazyVGrid(columns: GridLayout.columns, spacing: 2) {
                        ForEach(photos) { photo in
                            Button { zoom = photo } label: { BadgedTile(photo: photo, mark: nil) }
                                .buttonStyle(.plain)
                                .overlay(alignment: .topTrailing) {
                                    Button { library.choices.set([photo.id], to: nil) } label: {
                                        Image(systemName: "minus.circle.fill").font(.system(size: 21))
                                            .symbolRenderingMode(.palette).foregroundStyle(.black, .white)
                                            .frame(width: 44, height: 44).contentShape(Rectangle())
                                    }.accessibilityLabel("移出列表")
                                }
                        }
                    }
                }.scrollIndicators(.hidden)
                Divider()
                if mark == .discard {
                    VStack(spacing: 12) {
                        Text("开启 iCloud 照片后，删除会同步到其他设备。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button(role: .destructive) { batch = ids; confirm = true } label: {
                            Label("从系统图库删除 \(ids.count) 张", systemImage: "trash").frame(maxWidth: .infinity)
                        }.buttonStyle(.borderedProminent).controlSize(.large)
                    }.padding()
                } else {
                    VStack(spacing: 12) {
                        HStack {
                            TextField("新相簿名称", text: $albumName).textFieldStyle(.plain)
                                .padding(12).background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                            Button("新建并加入") { submit(.create(name), ids: ids) }
                                .buttonStyle(.borderedProminent).disabled(name.isEmpty)
                        }
                        if !library.snapshot.albums.isEmpty {
                            Menu {
                                ForEach(library.snapshot.albums, id: \.localIdentifier) { album in
                                    Button(album.localizedTitle ?? "未命名相簿") { submit(.album(album), ids: ids) }
                                }
                            } label: {
                                Label("加入已有相簿", systemImage: "folder.badge.plus").frame(minHeight: 44)
                            }
                        } else if library.status == .limited {
                            Text("当前仅能访问部分照片，已有相簿可能不可见。").font(.footnote)
                        }
                    }.padding()
                }
            }
        }
        .disabled(working || library.loading)
        .interactiveDismissDisabled(working)
        .overlay { if working || library.loading { ProgressView().padding().background(.regularMaterial, in: Circle()) } }
        .alert("清空标记？", isPresented: $clear) {
            Button("仅清空标记") { library.choices.set(ids, to: nil) }
            Button("取消", role: .cancel) {}
        } message: { Text("照片会保留在系统图库中。") }
        .alert("确认从图库删除 \(batch.count) 张照片？", isPresented: $confirm) {
            Button("继续删除", role: .destructive) { submit(.delete, ids: batch) }
            Button("取消", role: .cancel) {}
        } message: { Text("这会删除原照片，包括已收藏的照片。开启 iCloud 照片时，其他设备上的副本也会同步删除。") }
        .alert("请检查", isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } })) {
            Button("知道了", role: .cancel) { library.message = nil }
        } message: { Text(library.message ?? "") }
        .sheet(item: $zoom) { photo in
            VStack {
                Text(photo.date).font(.headline)
                Picture(photo: photo, large: true)
                HStack {
                    Button("移出列表") { library.choices.set([photo.id], to: nil); zoom = nil }
                    Spacer()
                    Button("返回") { zoom = nil }
                }.padding()
            }.padding(.vertical)
        }
    }
}
