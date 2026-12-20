import SwiftUI
import ImageIO
import MapKit
@preconcurrency import Photos

struct MediaMetadata {
    var filename: String?
    var format: String?
    var bytes: Int?
    var camera: String?
    var lens: String?
    var exposure: [String] = []

    static func read(_ photo: Photo) async -> Self {
        var value = MediaMetadata()
        let resources = PHAssetResource.assetResources(for: photo.asset)
        if let file = resources.first(where: { $0.type == (photo.video ? .video : .photo) }) ?? resources.first {
            if #available(iOS 27, macOS 27, *) {
                value.filename = file.filename
                value.bytes = file.dataSize
            } else {
                value.filename = file.originalFilename
            }
            if let name = value.filename {
                value.format = (name as NSString).pathExtension.uppercased()
            }
        }
        guard !photo.video else { return value }
        // Read only the header of a local file. Never download an original just to open the panel.
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = false
        let input: PHContentEditingInput? = await withCheckedContinuation { continuation in
            photo.asset.requestContentEditingInput(with: options) { input, _ in
                continuation.resume(returning: input)
            }
        }
        guard let url = input?.fullSizeImageURL else { return value }
        if value.bytes == nil { value.bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return value }
        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            value.camera = tiff[kCGImagePropertyTIFFModel] as? String
        }
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            value.lens = exif[kCGImagePropertyExifLensModel] as? String
            if let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first {
                value.exposure.append("ISO \(iso)")
            }
            if let length = exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber, length.intValue > 0 {
                value.exposure.append("\(length) mm")
            }
            if let f = exif[kCGImagePropertyExifFNumber] as? NSNumber {
                value.exposure.append(String(format: "ƒ/%.3g", f.doubleValue))
            }
            if let t = exif[kCGImagePropertyExifExposureTime] as? Double, t > 0 {
                value.exposure.append(t < 0.5 ? String(format: "1/%.0f s", 1/t) : String(format: "%.3g s", t))
            }
        }
        return value
    }
}

struct PhotoDetails: View {
    let photo: Photo
    @Environment(\.dismiss) private var dismiss
    @State private var metadata = MediaMetadata()
    @State private var loading = true
    @State private var mapVisible = false
    @State private var adding: AssetBatch?

    private var date: String {
        guard let date = photo.asset.creationDate else { return "日期未知" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日 EEEE HH:mm"
        return formatter.string(from: date)
    }

    private var dimensions: String {
        let w = photo.asset.pixelWidth, h = photo.asset.pixelHeight
        var parts = [photo.video ? photo.duration : String(format: "%.1f MP", Double(w*h)/1e6), "\(w) × \(h)"]
        if let bytes = metadata.bytes {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
        }
        return parts.joined(separator: "  ·  ")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(date).font(.headline).fixedSize(horizontal: false, vertical: true)
                        Label(metadata.filename ?? (loading ? "正在读取" : "文件名不可用"),
                              systemImage: photo.video ? "film" : "photo")
                            .font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                    Button { adding = AssetBatch([photo.id]) } label: {
                        Image(systemName: "plus.circle").font(.title3).frame(width: 44, height: 44)
                    }.accessibilityLabel("添加到")
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.subheadline.bold())
                            .frame(width: 32, height: 32).background(.secondary.opacity(0.12), in: Circle())
                    }.buttonStyle(.plain).accessibilityLabel("关闭详情")
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(metadata.camera ?? (photo.video ? "视频" : photo.screenshot ? "截屏" : "照片"))
                            .font(.headline)
                        Spacer()
                        if let type = metadata.format, !type.isEmpty {
                            Text(type).font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                                .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                    Divider()
                    if let lens = metadata.lens { Text(lens).foregroundStyle(.secondary) }
                    Text(dimensions).monospacedDigit().minimumScaleFactor(0.8)
                    if !metadata.exposure.isEmpty {
                        Divider()
                        Text(metadata.exposure.joined(separator: "   ·   ")).font(.footnote).foregroundStyle(.secondary)
                    }
                }.font(.subheadline).padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.background, in: RoundedRectangle(cornerRadius: 18))
                if let coordinate = photo.asset.location?.coordinate {
                    if mapVisible {
                        Map(initialPosition: .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 1800,
                                                                         longitudinalMeters: 1800)), interactionModes: []) {
                            Marker("拍摄地点", coordinate: coordinate)
                        }.frame(height: 160).clipShape(RoundedRectangle(cornerRadius: 18))
                    } else {
                        Button { mapVisible = true } label: {
                            Label("查看拍摄地点", systemImage: "map").frame(maxWidth: .infinity, minHeight: 48)
                        }.background(.background, in: RoundedRectangle(cornerRadius: 16))
                    }
                }
            }.padding(20).padding(.top, 12)
        }
        .background(Color.galleryCanvas.ignoresSafeArea())
        .sheet(item: $adding) { batch in AlbumPicker(batch: batch) }
        .task(id: photo.id) {
            metadata = await MediaMetadata.read(photo)
            loading = false
        }
        .edgeBack { dismiss() }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
}
