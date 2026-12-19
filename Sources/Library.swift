import SwiftUI
@preconcurrency import Photos

struct Photo: Identifiable {
    let asset: PHAsset
    let id: String
    let day: PhotoDay?
    let screenshot: Bool
    let favorite: Bool
    var addedDay: PhotoDay?
    var addedDate: Date?
    var live: Bool { asset.mediaSubtypes.contains(.photoLive) }
    var video: Bool { asset.mediaType == .video }
    var duration: String {
        let seconds = Int(asset.duration.rounded())
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
    var date: String {
        asset.creationDate?.formatted(.dateTime.year().month().day().hour().minute()) ?? "日期未知"
    }
}

struct Snapshot {
    let revision = UUID()
    var photos: [Photo] = []
    var byID: [String: Photo] = [:]
    var additionOrder: [String] = []
    var albums: [PHAssetCollection] = []
    var visibleAlbums: [PHAssetCollection] = []
    var albumNames: [String: String] = [:]
    var albumPhotos: [String: [String]] = [:]

    func cameraIDs() async -> Set<String> {
        let task = Task.detached(priority: .userInitiated) {
            var ids = Set<String>()
            for photo in photos where !photo.video && !photo.screenshot {
                guard !Task.isCancelled else { break }
                if photo.live || !photo.asset.mediaSubtypes.intersection([.photoPanorama, .photoDepthEffect, .photoHDR]).isEmpty {
                    ids.insert(photo.id)
                    continue
                }
                let name: String? = autoreleasepool {
                    if #available(iOS 27, macOS 27, *) { return photo.asset.extendedMetadata.originalFilename }
                    return PHAssetResource.assetResources(for: photo.asset).first { $0.type == .photo }?.originalFilename
                }
                if name.map(TimelineFilter.looksLikeCameraPhoto) == true { ids.insert(photo.id) }
            }
            return ids
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    static func read() -> Self {
        var result = Snapshot()
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.includeHiddenAssets = false
        options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d",
                                        PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        let assets = PHAsset.fetchAssets(with: options)
        let calendar = Calendar(identifier: .gregorian)
        assets.enumerateObjects { a, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            var item = Photo(asset: a, id: a.localIdentifier,
                             day: a.creationDate.map { PhotoDay($0, calendar: calendar) },
                             screenshot: a.mediaSubtypes.contains(.photoScreenshot) || a.mediaSubtypes.contains(.videoScreenRecording),
                             favorite: a.isFavorite)
            if #available(iOS 26, macOS 26, *) {
                item.addedDate = a.addedDate
                item.addedDay = item.addedDate.map { PhotoDay($0, calendar: calendar) }
            }
            result.photos.append(item)
            result.byID[item.id] = item
        }
        if #available(iOS 26, macOS 26, *) {
            result.additionOrder = result.photos.sorted {
                ($0.addedDate ?? .distantPast) > ($1.addedDate ?? .distantPast)
            }.map(\.id)
        }
        let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        albums.enumerateObjects { album, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            if album.canPerform(.addContent) { result.albums.append(album) }
            let members = PHAsset.fetchAssets(in: album, options: options)
            var ids: [String] = []
            members.enumerateObjects { asset, _, end in
                if Task.isCancelled { end.pointee = true; return }
                let id = asset.localIdentifier
                guard result.byID[id] != nil else { return }
                ids.append(id)
                if result.albumNames[id] == nil { result.albumNames[id] = album.localizedTitle ?? "未命名相册" }
            }
            if !ids.isEmpty {
                result.visibleAlbums.append(album)
                result.albumPhotos[album.localIdentifier] = ids
            }
        }
        return result
    }
}

enum Destination {
    case delete
    case create(String)
    case album(PHAssetCollection)
    var deleting: Bool { if case .delete = self { return true }; return false }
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

    func toggleFavorite(_ photo: Photo) async {
        guard allowed, !loading, !saving, photo.asset.canPerform(.properties) else {
            message = "这项内容暂时无法更改收藏状态。"
            return
        }
        saving = true
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest(for: photo.asset).isFavorite = !photo.favorite
            }
        } catch { message = "收藏操作未完成。\n" + error.localizedDescription }
        saving = false
        await refresh()
    }

    // Confirm against the exact IDs shown for review. Never expand the batch during a write.
    func apply(_ ids: [String], to target: Destination) async -> Bool {
        guard !saving, !loading, allowed, ids.allSatisfy({ snapshot.byID[$0] != nil }),
              target.deleting ? Deletion(ids) != nil : choices.matches(ids, .collect) else {
            message = "列表已变化，请刷新后重新核对。"
            return false
        }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        guard assets.count == ids.count else {
            message = "有项目已不可用，本次没有修改。请刷新后再试。"
            return false
        }
        if case .delete = target {
            for i in 0..<assets.count where !assets.object(at: i).canPerform(.delete) {
                message = "所选项目中有不允许删除的内容，本次未删除任何项目。"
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
            choices.set(ids, to: target.deleting ? nil : .keep)
            persist()
            await refresh()
            return true
        } catch {
            saving = false
            message = "操作未完成。\n" + error.localizedDescription
            return false
        }
    }
}
