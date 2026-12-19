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
