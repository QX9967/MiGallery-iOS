import Foundation

enum Mark: String, Codable, CaseIterable, Identifiable {
    case collect = "归类", discard = "待删除", keep = "保留"
    var id: Self { self }
    var icon: String {
        switch self {
        case .collect: return "folder.badge.plus"
        case .discard: return "trash"
        case .keep: return "checkmark"
        }
    }
    static func gesture(x: Double, y: Double) -> Self? {
        if y < -72 && abs(y) > abs(x) * 1.2 { return .discard }
        if abs(x) > 72 && abs(x) > abs(y) * 1.2 { return x < 0 ? .collect : .keep }
        return nil
    }
}

// One decision per asset. Only an explicit, frozen review list can reach PhotoKit.
struct Decisions: Codable {
    private(set) var marks: [String: Mark] = [:]
    subscript(_ id: String) -> Mark? { marks[id] }
    mutating func set(_ ids: [String], to mark: Mark?) {
        for id in ids { marks[id] = mark }
    }
    mutating func prune(to available: Set<String>) {
        marks = marks.filter { available.contains($0.key) }
    }
    func matches(_ ids: [String], _ mark: Mark) -> Bool {
        !ids.isEmpty && Set(ids).count == ids.count && ids.allSatisfy { marks[$0] == mark }
    }
}

struct Session {
    let ids: [String]
    private(set) var index = 0
    private var history: [(String, Mark?)] = []
    init(_ ids: [String]) { self.ids = ids }
    var current: String? { index < ids.count ? ids[index] : nil }
    var canUndo: Bool { !history.isEmpty }
    mutating func advance(_ mark: Mark, in state: inout Decisions) {
        guard let id = current else { return }
        history.append((id, state[id]))
        state.set([id], to: mark)
        index += 1
    }
    mutating func undo(in state: inout Decisions) {
        guard let (id, old) = history.popLast() else { return }
        index -= 1
        state.set([id], to: old)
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
