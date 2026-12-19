import Foundation
import CoreGraphics

struct AssetBatch: Identifiable {
    let id = UUID()
    let ids: [String]
    init?(_ ids: [String]) {
        guard !ids.isEmpty, Set(ids).count == ids.count else { return nil }
        self.ids = ids
    }
}

enum TimelineMode: String, CaseIterable {
    case day = "日视图", month = "月视图", year = "年视图", flat = "平铺视图"

    var columns: Int {
        switch self {
        case .day: return 4
        case .month: return 5
        case .year: return 7
        case .flat: return 3
        }
    }

    func scaled(by scale: Double) -> Self {
        switch (self, scale) {
        case (.year, 1.15...): return .month
        case (.month, 1.15...): return .day
        case (.day, ...0.85): return .month
        case (.month, ...0.85): return .year
        default: return self
        }
    }
}

struct PhotoDay: Equatable {
    let year: Int
    let month: Int
    let day: Int

    init(_ date: Date, calendar: Calendar) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        year = parts.year!
        month = parts.month!
        day = parts.day!
    }

    func isAnniversary(of today: Self) -> Bool {
        year < today.year && month == today.month && day == today.day
    }

    func title(_ mode: TimelineMode) -> String {
        switch mode {
        case .day: return "\(year)年\(month)月\(day)日"
        case .month: return "\(year)年\(month)月"
        case .year: return "\(year)年"
        case .flat: return ""
        }
    }

    func matches(_ query: String) -> Bool {
        let numeric = String(format: "%04d-%02d-%02d", year, month, day)
        return title(.day).contains(query) || numeric.contains(query.replacingOccurrences(of: "/", with: "-"))
    }
}

extension Set where Element == String {
    mutating func toggleGroup(_ ids: [String]) {
        if isSuperset(of: ids) { subtract(ids) }
        else { formUnion(ids) }
    }
}

enum PagingAxis {
    case horizontal, vertical

    static func lock(x: Double, y: Double) -> Self? {
        guard max(abs(x), abs(y)) >= 9 else { return nil }
        return abs(y) > abs(x) ? .vertical : .horizontal
    }
}

enum PreviewSwipe {
    case details, close
    static func resolve(x: Double, y: Double, predictedY: Double) -> Self? {
        guard abs(y) > abs(x) * 1.5, abs(y) > 32,
              abs(y) >= 80 || (predictedY * y > 0 && abs(predictedY) > 180) else { return nil }
        return y > 0 ? .close : .details
    }
}

enum SceneWords {
    // Match whole Vision identifiers, so "海" won't find seafood or a car seat.
    private static let groups: [([String], [String])] = [
        (["海","大海","海洋","海边","海景","海水","海岸"], ["ocean","beach","shore","surfing"]),
        (["沙滩","海滩"], ["beach","shore"]), (["船","轮船"], ["boat","watercraft"]),
        (["天空","蓝天"], ["sky","cloudy"]), (["晚霞","日落","日出","夕阳"], ["sunset_sunrise"]),
        (["夜景","星空"], ["night_sky"]), (["山","高山","山景"], ["mountain"]),
        (["风景","自然"], ["mountain","ocean","sky","forest","lake","river","waterfall"]),
        (["水","水面"], ["water","water_body","ocean","river","lake"]),
        (["湖","湖泊"], ["lake"]), (["河","河流"], ["river"]), (["瀑布"], ["waterfall"]),
        (["雪","雪景"], ["snow"]), (["月亮"], ["moon"]), (["彩虹"], ["rainbow"]),
        (["花","鲜花","花朵"], ["flower","sunflower"]), (["植物"], ["plant","tree","flower"]),
        (["树","树林","森林"], ["tree","forest"]), (["动物"], ["animal","cat","dog","bird","fish"]),
        (["猫","猫咪","小猫"], ["cat"]), (["狗","小狗","狗狗"], ["dog"]), (["宠物"], ["cat","dog"]),
        (["鸟"], ["bird"]), (["鱼"], ["fish"]), (["海鲜","虾"], ["seafood"]),
        (["人","人物","人像"], ["people","baby","child"]), (["宝宝","小孩","孩子"], ["baby","child"]),
        (["食物","美食","吃的"], ["food","cake","fruit","seafood"]), (["水果"], ["fruit"]),
        (["蛋糕"], ["cake"]), (["咖啡"], ["coffee"]), (["车","汽车"], ["car"]),
        (["火车"], ["train","train_real"]), (["飞机"], ["airplane"]), (["自行车"], ["bicycle"]),
        (["建筑","楼房"], ["building","cityscape"]), (["城市"], ["cityscape","street"]),
        (["桥"], ["bridge"]), (["烟花"], ["fireworks"]), (["文档","文件"], ["document"])
    ]

    static func acceptedTags(_ observations: [(String, Float)]) -> [String] {
        // A seascape inside a screenshot can rank below the screenshot and generic water tags.
        let hasWater = observations.contains { $0.0 == "water_body" && $0.1 >= 0.25 }
        return observations.filter { name, confidence in
            confidence >= 0.18 || (hasWater && name == "ocean" && confidence >= 0.12)
        }.prefix(16).map(\.0)
    }

    static func labels(for term: String) -> Set<String> {
        if let group = groups.first(where: { $0.0.contains(term) }) { return Set(group.1) }
        guard term.first?.isLetter == true, term.allSatisfy({ $0.isASCII }) else { return [] }
        return [term.lowercased().replacingOccurrences(of: " ", with: "_")]
    }
}

struct MediaAdjustments: Codable, Equatable {
    var ratio = 0.0
    var zoom = 1.0
    var horizontal = 0.5
    var vertical = 0.5
    var style = ToneStyle.original
    var strength = 0.8
    var brightness = 0.0
    var contrast = 1.0
    var saturation = 1.0
    var volume = 1.0
    var coverTime: Double?
    var start = 0.0
    var end: Double?

    // Work in upright Core Image coordinates, with the origin at the bottom left.
    func cropRect(_ extent: CGRect) -> CGRect {
        guard extent.width > 0, extent.height > 0 else { return .zero }
        let aspect = ratio > 0 ? ratio : extent.width / extent.height
        let width = min(extent.width, extent.height * aspect) / max(zoom, 1)
        let height = min(extent.height, extent.width / aspect) / max(zoom, 1)
        return CGRect(x: extent.minX + (extent.width - width) * min(1, max(0, horizontal)),
                      y: extent.minY + (extent.height - height) * (1 - min(1, max(0, vertical))),
                      width: width, height: height)
    }
}

enum TimelineFilter: String, CaseIterable {
    case all = "全部照片", camera = "相机照片", unfiled = "不显示自建相册"

    static func looksLikeCameraPhoto(_ filename: String) -> Bool {
        let name = (filename.uppercased() as NSString).deletingPathExtension
        for prefix in ["IMG_", "IMG-", "DSC_", "DSCF", "DSC", "_DSC", "PXL_", "MVIMG_", "DJI_"] where name.hasPrefix(prefix) {
            let number = name.dropFirst(prefix.count).drop(while: { $0 == "E" })
            return number.prefix(4).count == 4 && number.prefix(4).allSatisfy(\.isNumber)
        }
        return false
    }
}

// Hit-test the entire segment between input samples, including skipped tiles.
struct SweepSelection {
    private(set) var last: CGPoint?
    private(set) var visited: Set<String> = []
    private var adding = true

    mutating func begin(at point: CGPoint, frames: [String: CGRect], selected: Set<String>) -> Bool {
        self = Self()
        guard let first = frames.first(where: { $0.value.contains(point) }) else { return false }
        last = point
        adding = !selected.contains(first.key)
        return true
    }

    mutating func move(to point: CGPoint, frames: [String: CGRect], selection: inout Set<String>) {
        guard let start = last else { return }
        last = point
        for (id, rect) in frames where !visited.contains(id) {
            var lower = 0.0, upper = 1.0
            func crosses(_ a: Double, _ b: Double, _ minValue: Double, _ maxValue: Double) -> Bool {
                if a == b { return a >= minValue && a <= maxValue }
                let t1 = (minValue - a) / (b - a), t2 = (maxValue - a) / (b - a)
                lower = max(lower, min(t1, t2))
                upper = min(upper, max(t1, t2))
                return lower <= upper
            }
            if crosses(start.x, point.x, rect.minX, rect.maxX) && crosses(start.y, point.y, rect.minY, rect.maxY) {
                visited.insert(id)
                if adding { selection.insert(id) } else { selection.remove(id) }
            }
        }
    }
}

enum ToneStyle: String, CaseIterable, Codable {
    case original = "原片", amber = "琥珀色", gold = "金色", cool = "冷调", rose = "玫瑰色"
    var rgb: (Double, Double, Double) {
        switch self {
        case .original: return (1, 1, 1)
        case .amber: return (1.18, 0.97, 0.70)
        case .gold: return (1.13, 1.06, 0.76)
        case .cool: return (0.81, 1.01, 1.19)
        case .rose: return (1.17, 0.87, 1.03)
        }
    }
}

enum GallerySwipe {
    static func startsHorizontal(_ translation: CGPoint) -> Bool {
        abs(translation.x) > abs(translation.y) * 1.25
    }

    static func destination(albums: Bool, x: CGFloat, predictedX: CGFloat, cancelled: Bool) -> Bool {
        guard !cancelled else { return albums }
        let step = direction(CGSize(width: x, height: 0), predicted: CGSize(width: predictedX, height: 0))
        return step == 0 ? albums : step > 0
    }

    static func direction(_ translation: CGSize, predicted: CGSize) -> Int {
        let dx = translation.width
        guard abs(dx) > 30, abs(dx) > abs(translation.height) * 1.5,
              abs(dx) > 85 || (dx * predicted.width > 0 && abs(predicted.width) > 165) else { return 0 }
        return dx < 0 ? 1 : -1
    }
}

struct PreviewLanding {
    let thumbnail: CGRect
    let scale: CGFloat
    let offset: CGSize

    init?(image: CGSize, viewer: CGRect, thumbnail: CGRect) {
        guard image.width > 0, image.height > 0, !viewer.isEmpty, !thumbnail.isEmpty else { return nil }
        let fit = min(viewer.width / image.width, viewer.height / image.height)
        let fill = max(thumbnail.width / image.width, thumbnail.height / image.height)
        self.thumbnail = thumbnail
        scale = fill / fit
        offset = CGSize(width: thumbnail.midX - viewer.midX, height: thumbnail.midY - viewer.midY)
    }
}
