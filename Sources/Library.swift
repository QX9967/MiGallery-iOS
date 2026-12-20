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
    var canRestore: Bool { asset.hasAdjustments && asset.canPerform(.content) }
    var restoreTitle: String { video ? "恢复原视频" : "恢复原图" }
    var duration: String {
        let seconds = Int(asset.duration.rounded())
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
    var date: String {
        asset.creationDate?.formatted(.dateTime.year().month().day().hour().minute()) ?? "日期未知"
    }
}

struct CategoryCard: Identifiable {
    let id: Scope
    let cover: Photo?
    let count: Int
}

struct Snapshot {
    var categories: [CategoryCard] = []
    private var anniversaries = [Int: [Int]]()

    func memories(on date: PhotoDay, before currentYear: Int? = nil) -> [Photo] {
        // Indices retain the snapshot's descending capture order, including leap days.
        (anniversaries[date.monthDay] ?? []).compactMap { index in
            let photo = photos[index]
            return photo.day?.isAnniversary(of: date, before: currentYear) == true ? photo : nil
        }
    }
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
        result.prepareCategories()
        return result
    }
}

enum Destination {
    case delete
    case create(String)
    case album(PHAssetCollection)
}

@MainActor
final class Library: ObservableObject {
    @Published private(set) var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published private(set) var snapshot = Snapshot()
    @Published private(set) var loading = false
    @Published private(set) var saving = false
    @Published var message: String?
    private var scan: Task<Snapshot, Never>?
    private var generation = 0
    var allowed: Bool { status == .authorized || status == .limited }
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

    func restoreOriginal(_ photo: Photo) async throws {
        guard allowed, !saving, !loading, photo.canRestore else {
            throw EditError("暂时无法恢复，请刷新图库后重试。")
        }
        saving = true
        do {
            try await Self.restoreContent(photo)
        } catch {
            saving = false
            throw error
        }
        saving = false
        await refresh()
    }

    private nonisolated static func restoreContent(_ photo: Photo) async throws {
        // PhotoKit requires original resources on device before reverting.
        // Stream them through the resource manager without buffering a movie.
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        let originals: Set<PHAssetResourceType> = [.photo, .alternatePhoto, .video, .pairedVideo, .audio]
        for resource in PHAssetResource.assetResources(for: photo.asset) where originals.contains(resource.type) {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
                PHAssetResourceManager.default().requestData(for: resource, options: options,
                    dataReceivedHandler: { _ in }, completionHandler: { error in
                        if let error { completion.resume(throwing: error) }
                        else { completion.resume() }
                    })
            }
        }
        try Task.checkCancellation()
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [photo.id], options: nil)
        guard let fresh = assets.firstObject, fresh.hasAdjustments, fresh.canPerform(.content),
              fresh.modificationDate == photo.asset.modificationDate else {
            throw EditError("照片或视频已变化，请刷新图库后重新确认。")
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: fresh).revertAssetContentToOriginal()
        }
    }

    // Only submit the IDs captured when the user tapped. PhotoKit owns confirmation.
    func apply(_ ids: [String], to target: Destination) async -> Bool {
        guard !saving, !loading, allowed, ids.allSatisfy({ snapshot.byID[$0] != nil }),
              !ids.isEmpty, Set(ids).count == ids.count else {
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
            await refresh()
            return true
        } catch {
            saving = false
            let failure = error as NSError
            if (failure.domain == PHPhotosErrorDomain && failure.code == PHPhotosError.Code.userCancelled.rawValue)
                || (failure.domain == NSCocoaErrorDomain && failure.code == NSUserCancelledError) {
                return false
            }
            message = "操作未完成。\n" + error.localizedDescription
            return false
        }
    }
}

extension Snapshot {
    // The two tabs share this snapshot. Compute counts once during refresh,
    // not for every preview dismissal or every change to the selection.
    mutating func prepareCategories() {
        let cards = Scope.allCases.map { category in
            let items = photos(in: category)
            return CategoryCard(id: category, cover: items.first, count: items.count)
        }
        categories = cards
        anniversaries.removeAll(keepingCapacity: true)
        for (index, photo) in photos.enumerated() {
            if let day = photo.day { anniversaries[day.monthDay, default: []].append(index) }
        }
    }

    func photos(in category: Scope) -> [Photo] {
        switch category {
        case .all: return photos
        case .screenshots: return photos.filter(\.screenshot)
        case .favorites: return photos.filter(\.favorite)
        case .videos: return photos.filter(\.video)
        case .live: return photos.filter(\.live)
        case .portrait: return photos.filter { $0.asset.mediaSubtypes.contains(.photoDepthEffect) }
        case .panorama: return photos.filter { $0.asset.mediaSubtypes.contains(.photoPanorama) }
        case .slowMotion: return photos.filter { $0.asset.mediaSubtypes.contains(.videoHighFrameRate) }
        case .timeLapse: return photos.filter { $0.asset.mediaSubtypes.contains(.videoTimelapse) }
        }
    }
}
