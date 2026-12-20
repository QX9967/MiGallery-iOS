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
}

// Keep continuous gesture input, then fill the screen with whole columns.
struct ThumbnailZoom {
    static let gap = 1.5
    static let range = (1.0 / 15)...0.5
    let fraction: Double
    let overshoot: Double

    init(_ requested: Double) {
        fraction = min(Self.range.upperBound, max(Self.range.lowerBound, requested))
        let excess = requested / fraction - 1
        overshoot = 1 + 0.1 * excess / (0.25 + abs(excess))
    }

    var columns: Int { Int(floor(1 / fraction + 1e-8)) }

    var snapped: Self {
        let wider = 1 / Double(columns)
        let narrower = 1 / Double(min(15, columns + 1))
        return Self(wider - fraction < fraction - narrower ? wider : narrower)
    }

    var compact: Bool { columns >= 10 }
    func grouping(_ preferred: TimelineMode) -> TimelineMode { compact ? .flat : preferred }

    func side(in width: Double) -> Double {
        max(1, (width + Self.gap) * fraction - Self.gap)
    }

    // Use stable size buckets to reuse decoded images throughout a pinch.
    func pixelSide(width: Double, displayScale: Double) -> Int {
        if compact { return 64 }
        let pixels = side(in: width) * displayScale
        return [128, 224, 320, 448, 640].first { Double($0) >= pixels } ?? 768
    }
}

enum MovieScrub {
    static func position(from start: Double, translation: Double, width: Double, duration: Double) -> Double {
        min(duration, max(0, start + translation / max(1, width) * duration))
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

    func isAnniversary(of date: Self, before currentYear: Int? = nil) -> Bool {
        year < (currentYear ?? date.year) && monthDay == date.monthDay
    }

    var monthDay: Int { month * 100 + day }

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

struct EditHistory<Value: Equatable> {
    private(set) var value: Value
    private var past = [Value]()
    private var future = [Value]()
    private var baseline: Value?
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    init(_ value: Value) { self.value = value }
    mutating func begin() { if baseline == nil { baseline = value } }
    mutating func set(_ new: Value) {
        guard new != value else { return }
        if baseline == nil { record(value) }
        value = new
    }
    mutating func finish() {
        if let baseline, value != baseline { record(baseline) }
        baseline = nil
    }
    private mutating func record(_ old: Value) {
        past.append(old)
        if past.count > 60 { past.removeFirst() }
        future.removeAll()
    }
    mutating func undo() {
        finish()
        guard let old = past.popLast() else { return }
        future.append(value)
        value = old
    }
    mutating func redo() {
        finish()
        guard let next = future.popLast() else { return }
        past.append(value)
        value = next
    }
}

struct EditorMark: Codable, Equatable {
    enum Tool: String, CaseIterable, Codable {
        case pen = "画笔", mosaic = "马赛克", eraser = "橡皮擦", box = "矩形", text = "文字", signature = "签名", sticker = "贴纸"
    }
    var tool: Tool
    var points: [CGPoint]
    var color: Int = 0
    var width: Double = 0.012
    var text = ""

    func hits(_ point: CGPoint) -> Bool {
        guard let first = points.first, let last = points.last else { return false }
        if tool == .text || tool == .sticker {
            return abs(point.y - first.y) < width && abs(point.x - first.x) < max(0.06, width * Double(text.count) / 2)
        }
        if tool == .box {
            return CGRect(x: first.x, y: first.y, width: last.x - first.x, height: last.y - first.y)
                .standardized.insetBy(dx: -0.03, dy: -0.03).contains(point)
        }
        var a = first
        for b in points {
            let dx = b.x - a.x, dy = b.y - a.y
            let t = min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / max(0.000001, dx * dx + dy * dy)))
            if hypot(point.x - a.x - t * dx, point.y - a.y - t * dy) < max(0.035, width) { return true }
            a = b
        }
        return false
    }
}

struct PhotoLook: Codable, Equatable {
    enum Preset: String, CaseIterable, Codable {
        case coolRose = "冷调玫瑰色", neutral = "中性", roseGold = "玫瑰金色", gold = "金色", amber = "琥珀色"
        case standard = "标准", vivid = "鲜明", natural = "自然", luminous = "耀目", dramatic = "反差色"
        case quiet = "安静", cozy = "温馨", ethereal = "飘渺", darkMono = "暗色黑白", contrastMono = "黑白对比"

        var monochrome: Bool { self == .darkMono || self == .contrastMono }
    }

    var preset: Preset = .standard
    var tone = 0
    var color = 0
    var intensity = 100
    var isNeutral: Bool { intensity == 0 || (preset == .standard && tone == 0 && color == 0) }

    // Grid coordinates are normalized, with the origin at the top left.
    var point: CGPoint {
        CGPoint(x: 0.5 + Double(color) / 200, y: 0.5 - Double(tone) / 200)
    }

    mutating func move(to point: CGPoint) {
        func axis(_ value: Double) -> Int {
            let n = Int((min(1, max(-1, value)) * 100).rounded())
            return abs(n) <= 2 ? 0 : n
        }
        color = axis(2 * point.x - 1)
        tone = axis(1 - 2 * point.y)
    }
}

// Auto writes the same values as the manual controls. Retain both endpoints
// so intensity changes never accumulate rounding errors or stack a second pass.
struct AutomaticCorrection: Codable, Equatable {
    enum Channel: String, Codable {
        case exposure, brilliance, highlights, shadows, contrast, brightness, blackPoint, vibrance

        var key: WritableKeyPath<MediaAdjustments, Double> {
            switch self {
            case .exposure: return \.exposure
            case .brilliance: return \.brilliance
            case .highlights: return \.highlights
            case .shadows: return \.shadows
            case .contrast: return \.contrast
            case .brightness: return \.brightness
            case .blackPoint: return \.blackPoint
            case .vibrance: return \.vibrance
            }
        }
    }
    struct Change: Codable, Equatable {
        let channel: Channel
        let start, target: Double
    }
    var changes: [Change]
    var intensity = 1.0
}

// Fixed for the editing session so video and Live Photos cannot flicker between frames.
struct StyleResponse: Codable, Equatable {
    let lighten, darken, contrast: Double
}

struct MediaAdjustments: Codable, Equatable {
    var styleResponse: StyleResponse?
    var turns = 0
    var mirrored = false
    var rotation = 0.0
    var keystoneX = 0.0
    var keystoneY = 0.0
    private(set) var automatic: AutomaticCorrection?
    var autoIntensity: Double {
        get { automatic?.intensity ?? 0 }
        set {
            guard var correction = automatic else { return }
            let amount = min(1, max(0, newValue))
            for change in correction.changes {
                self[keyPath: change.channel.key] = change.start + (change.target - change.start) * amount
            }
            correction.intensity = amount
            automatic = correction
        }
    }

    mutating func setAutomatic(_ correction: AutomaticCorrection?) {
        autoIntensity = 0
        automatic = correction
        autoIntensity = correction?.intensity ?? 0
    }

    mutating func setManual(_ key: WritableKeyPath<Self, Double>, value: Double) {
        // A manual override (including a reset to zero) owns this slider from now on.
        automatic?.changes.removeAll { $0.channel.key == key }
        if automatic?.changes.isEmpty == true { automatic = nil }
        self[keyPath: key] = value
    }
    var exposure = 0.0
    var brilliance = 0.0
    var blackPoint = 0.0
    var definition = 0.0
    var highlights = 0.0
    var shadows = 0.0
    var warmth = 0.0
    var tint = 0.0
    var vibrance = 0.0
    var sharpness = 0.0
    var vignette = 0.0
    var smooth = 0.0
    var marks = [EditorMark]()
    var maxSide = 0
    var musicVolume = 0.45

    var cropPreset = "自由"
    var ratio = 0.0
    var zoom = 1.0
    var horizontal = 0.5
    var vertical = 0.5
    private var photographicStyle: PhotoLook?
    var look: PhotoLook {
        get { photographicStyle ?? PhotoLook() }
        set { photographicStyle = newValue == PhotoLook() ? nil : newValue }
    }
    var brightness = 0.0
    var contrast = 1.0
    var saturation = 1.0
    var volume = 1.0
    var coverTime: Double?
    var start = 0.0
    var end: Double?

    mutating func resetCrop() {
        turns = 0
        mirrored = false
        rotation = 0
        keystoneX = 0
        keystoneY = 0
        cropPreset = "自由"
        ratio = 0
        zoom = 1
        horizontal = 0.5
        vertical = 0.5
    }

    // Translation is in upright image pixels with y increasing downwards.
    mutating func moveCrop(in box: CGRect, by delta: CGSize) {
        let rect = cropRect(box)
        let travelX = box.width - rect.width
        let travelY = box.height - rect.height
        if travelX > 0.001 { horizontal = min(1, max(0, horizontal + delta.width / travelX)) }
        if travelY > 0.001 { vertical = min(1, max(0, vertical + delta.height / travelY)) }
    }

    // Keep the source pixel under the fingers stationary as the visible rect shrinks.
    mutating func magnifyCrop(in box: CGRect, by scale: Double, anchor: CGPoint) {
        let old = cropRect(box)
        zoom = min(4, max(1, zoom * scale))
        let new = cropRect(box)
        func position(_ start: Double, _ extent: Double, _ before: Double, _ after: Double, _ point: Double) -> Double {
            guard extent - after > 0.001 else { return 0.5 }
            let origin = start * (extent - before) + min(1, max(0, point)) * (before - after)
            return min(1, max(0, origin / (extent - after)))
        }
        horizontal = position(horizontal, box.width, old.width, new.width, anchor.x)
        vertical = position(vertical, box.height, old.height, new.height, anchor.y)
    }

    // Positive deltas pull the moving corner inward. Keep the opposite corner fixed.
    mutating func resizeCorner(in box: CGRect, left: Bool, top: Bool, dx: Double, dy: Double,
                               initial: MediaAdjustments, lockedRatio: Double? = nil) {
        var start = initial
        if let lockedRatio { start.ratio = lockedRatio }
        // The drag, the fixed edge and the stored vertical offset all use
        // top-left coordinates. Convert the existing Core Image crop once.
        let source = start.cropRect(box)
        let rect = CGRect(x: source.minX, y: box.minY + (box.maxY - source.maxY),
                          width: source.width, height: source.height)
        let limitX = left ? rect.maxX - box.minX : box.maxX - rect.minX
        let limitY = top ? rect.maxY - box.minY : box.maxY - rect.minY
        var w = min(limitX, max(min(rect.width, box.width / 8), rect.width * (1 - dx)))
        var h = min(limitY, max(min(rect.height, box.height / 8), rect.height * (1 - dy)))
        if lockedRatio != nil {
            // Project the drag onto the diagonal. Switching the dominant axis
            // mid-drag used to flip the direction on a diagonal swipe.
            let w2 = rect.width * rect.width, h2 = rect.height * rect.height
            let change = (dx * w2 + dy * h2) / (w2 + h2)
            let factor = min(limitX / rect.width, limitY / rect.height, max(start.zoom / 4, 1 - change))
            w = rect.width * factor
            h = rect.height * factor
        } else if w < box.width / 4 && h < box.height / 4 {
            // Don't let the zoom limit enlarge the untouched dimension.
            if rect.width < box.width / 4 { h = box.height / 4 }
            else if rect.height < box.height / 4 { w = box.width / 4 }
            else if w / box.width > h / box.height { w = box.width / 4 }
            else { h = box.height / 4 }
        }
        ratio = w / h
        zoom = max(1, min(4, box.width / w, box.height / h))
        let actual = cropRect(box)
        let x = left ? rect.maxX - actual.width : rect.minX
        let y = top ? rect.maxY - actual.height : rect.minY
        horizontal = actual.width < box.width ? min(1, max(0, (x - box.minX) / (box.width - actual.width))) : 0.5
        vertical = actual.height < box.height ? min(1, max(0, (y - box.minY) / (box.height - actual.height))) : 0.5
    }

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
