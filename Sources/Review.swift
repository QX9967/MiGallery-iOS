import SwiftUI
import Photos

struct AlbumPicker: View {
    let batch: AssetBatch
    var onAdded: () -> Void = {}
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var albumName = ""
    @State private var working = false
    private var name: String { albumName.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func submit(_ target: Destination) {
        guard !working else { return }
        working = true
        Task {
            let ok = await library.apply(batch.ids, to: target)
            working = false
            if ok { onAdded(); dismiss() }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("取消") { dismiss() }.frame(minHeight: 44)
                Spacer()
                Text("添加到相册").font(.headline)
                Spacer()
                Text("\(batch.ids.count) 项").foregroundStyle(.secondary).monospacedDigit()
            }.padding(.horizontal, 20).padding(.vertical, 12)
            HStack(spacing: 12) {
                TextField("新相册名称", text: $albumName).textFieldStyle(.roundedBorder)
                Button("新建并加入") { submit(.create(name)) }
                    .disabled(name.isEmpty).buttonStyle(.borderedProminent)
            }.padding(.horizontal, 20).padding(.bottom, 12)
            if library.snapshot.albums.isEmpty {
                Spacer()
                Text(library.status == .limited ? "仅显示有权限添加的相册" : "暂无可添加的相册")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                List(library.snapshot.albums, id: \.localIdentifier) { album in
                    Button { submit(.album(album)) } label: {
                        HStack(spacing: 12) {
                            Group {
                                if let first = library.snapshot.albumPhotos[album.localIdentifier]?.first,
                                   let photo = library.snapshot.byID[first] {
                                    Picture(photo: photo).id(photo.id)
                                } else {
                                    Color.secondary.opacity(0.1).overlay { Image(systemName: "photo") }
                                }
                            }.frame(width: 50, height: 50).clipShape(RoundedRectangle(cornerRadius: 9))
                            Text(album.localizedTitle ?? "未命名相册")
                            Spacer()
                            Image(systemName: "plus").foregroundStyle(.blue)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.listStyle(.plain)
            }
        }
        .disabled(working || library.loading)
        .interactiveDismissDisabled(working)
        .overlay { if working { ProgressView().padding().background(.regularMaterial, in: Circle()) } }
        .alert("添加未完成", isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } })) {
            Button("知道了", role: .cancel) { library.message = nil }
        } message: { Text(library.message ?? "") }
        .edgeBack(enabled: !working) { dismiss() }
    }
}
