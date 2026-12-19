import SwiftUI
import Photos

struct Review: View {
    let mark: Mark
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: Run?
    @State private var albumName = ""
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
                    LazyVGrid(columns: GridLayout.columns(3), spacing: 2) {
                        ForEach(photos) { photo in
                            Button {
                                if let index = ids.firstIndex(of: photo.id) {
                                    zoom = Run(ids: ids, previewIndex: index)
                                }
                            } label: { BadgedTile(photo: photo, mark: nil) }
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
        .disabled(working || library.loading)
        .interactiveDismissDisabled(working || zoom != nil)
        .overlay { if working || library.loading { ProgressView().padding().background(.regularMaterial, in: Circle()) } }
        .alert("清空标记？", isPresented: $clear) {
            Button("仅清空标记") { library.choices.set(ids, to: nil) }
            Button("取消", role: .cancel) {}
        } message: { Text("照片和视频会保留在系统图库中。") }
        .alert("请检查", isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } })) {
            Button("知道了", role: .cancel) { library.message = nil }
        } message: { Text(library.message ?? "") }
        .edgeBack(enabled: zoom == nil && !working) { dismiss() }
        .allowsHitTesting(zoom == nil)
        .accessibilityHidden(zoom != nil)
        .overlay {
            if let zoom {
                PhotoBrowser(run: zoom, selecting: false, selection: .constant([]), reviewing: true) {
                    self.zoom = nil
                }.id(zoom.id).transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: zoom?.id)
    }
}

struct ConfirmDelete: ViewModifier {
    @EnvironmentObject private var library: Library
    @Binding var batch: Deletion?
    var onSuccess: ([String]) -> Void

    func body(content: Content) -> some View {
        content.alert("从系统图库删除 \(batch?.ids.count ?? 0) 项？", isPresented: Binding(
            get: { batch != nil }, set: { if !$0 { batch = nil } }
        ), presenting: batch) { request in
            Button("删除", role: .destructive) {
                Task {
                    if await library.apply(request.ids, to: .delete) { onSuccess(request.ids) }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("将删除本次选中的原件，包括已收藏的项目。开启 iCloud 照片时，删除会同步到其他设备。")
        }
    }
}
