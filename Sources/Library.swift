import SwiftUI
@preconcurrency import Photos

struct Photo: Identifiable {
    let asset: PHAsset
    let id: String
    let month: String
    let screenshot: Bool
    let favorite: Bool
    var date: String {
        asset.creationDate?.formatted(.dateTime.year().month().day().hour().minute()) ?? "日期未知"
    }
}

struct Snapshot {
    var photos: [Photo] = []
    var byID: [String: Photo] = [:]
    var albums: [PHAssetCollection] = []

    static func read() -> Self {
        var result = Snapshot()
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.includeHiddenAssets = false
        let assets = PHAsset.fetchAssets(with: .image, options: options)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月"
        assets.enumerateObjects { a, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            let item = Photo(asset: a, id: a.localIdentifier,
                             month: a.creationDate.map(formatter.string) ?? "日期未知",
                             screenshot: a.mediaSubtypes.contains(.photoScreenshot), favorite: a.isFavorite)
            result.photos.append(item)
            result.byID[item.id] = item
        }
        let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        albums.enumerateObjects { album, _, _ in
            if album.canPerform(.addContent) { result.albums.append(album) }
        }
        return result
    }
}

enum Destination {
    case delete
    case create(String)
    case album(PHAssetCollection)
    var mark: Mark { if case .delete = self { return .discard }; return .collect }
}

@MainActor
final class Library: ObservableObject {
    @Published private(set) var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published private(set) var snapshot = Snapshot()
    @Published private(set) var loading = false
    @Published private(set) var saving = false
    @Published var message: String?
    @Published var choices: Decisions {
        didSet {
            pendingSave?.cancel()
            pendingSave = Task {
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { persist() }
            }
        }
    }
    private var pendingSave: Task<Void, Never>?
    private var scan: Task<Snapshot, Never>?
    private var generation = 0
    private let file = URL.applicationSupportDirectory.appending(path: "decisions-v1.json")
    var allowed: Bool { status == .authorized || status == .limited }
    init() {
        choices = (try? JSONDecoder().decode(Decisions.self, from: Data(contentsOf: file))) ?? Decisions()
    }

    func persist() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(choices).write(to: file, options: .atomic)
        } catch { message = "整理记录保存失败，请检查手机储存空间。" }
    }

    func refresh(request: Bool = false) async {
        guard !saving else { return }
        if request { _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
        status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        generation += 1
        let version = generation
        scan?.cancel()
        guard allowed else { snapshot = Snapshot(); loading = false; return }
        loading = true
        let job = Task.detached(priority: .userInitiated) { Snapshot.read() }
        scan = job
        let fresh = await job.value
        guard version == generation else { return }
        snapshot = fresh
        if status == .authorized { choices.prune(to: Set(fresh.byID.keys)) }
        loading = false
        scan = nil
    }

    // Confirm against the exact IDs shown for review. Never expand the batch during a write.
    func apply(_ ids: [String], to target: Destination) async -> Bool {
        guard !saving, !loading, allowed, choices.matches(ids, target.mark) else {
            message = "列表已变化，请刷新后重新核对。"
            return false
        }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        guard assets.count == ids.count else {
            message = "有照片已不可用，本次没有修改。请刷新后再试。"
            return false
        }
        if case .delete = target {
            for i in 0..<assets.count where !assets.object(at: i).canPerform(.delete) {
                message = "有照片不允许删除，请移出待删除列表后再试。"
                return false
            }
        }
        if case .album(let album) = target, !album.canPerform(.addContent) {
            message = "该相簿不可写，请选择其他相簿。"
            return false
        }
        saving = true
        do {
            final class WriteFlag: @unchecked Sendable { var submitted = false }
            let flag = WriteFlag()
            try await PHPhotoLibrary.shared().performChanges {
                switch target {
                case .delete:
                    PHAssetChangeRequest.deleteAssets(assets)
                case .create(let name):
                    let change = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: name)
                    change.addAssets(assets)
                case .album(let album):
                    guard let change = PHAssetCollectionChangeRequest(for: album) else { return }
                    change.addAssets(assets)
                }
                flag.submitted = true
            }
            saving = false
            guard flag.submitted else { message = "相簿已变化，请重新选择。"; return false }
            choices.set(ids, to: target.mark == .collect ? .keep : nil)
            persist()
            await refresh()
            return true
        } catch {
            saving = false
            message = "操作未完成，已保留原来的标记。\n" + error.localizedDescription
            return false
        }
    }
}
