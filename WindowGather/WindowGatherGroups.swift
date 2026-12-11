import CoreGraphics
import Foundation

enum WindowGatherMode: String, CaseIterable, Equatable {
    case maximized = "全部最大化"
    case tiled = "按布局平铺"

    var symbol: String {
        switch self {
        case .maximized: "rectangle.inset.filled"
        case .tiled: "rectangle.split.2x2"
        }
    }
}

enum WindowGatherPreset: String, CaseIterable, Identifiable {
    case columns = "左右两等分"
    case threeColumns = "左右三等分"
    case rows = "上下两等分"
    case quadrants = "四等分"

    var id: Self { self }
    var hasRowDivider: Bool { self == .rows || self == .quadrants }

    var defaultColumnDividers: [CGFloat] {
        switch self {
        case .columns, .quadrants: [0.5]
        case .threeColumns: [1.0 / 3, 2.0 / 3]
        case .rows: []
        }
    }

    var regions: [String] {
        switch self {
        case .columns: ["左侧", "右侧"]
        case .threeColumns: ["左侧", "中间", "右侧"]
        case .rows: ["上方", "下方"]
        case .quadrants: ["左上", "右上", "左下", "右下"]
        }
    }
}

struct WindowGatherLayout: Equatable {
    private(set) var preset: WindowGatherPreset = .columns
    private(set) var columnDividers = WindowGatherPreset.columns.defaultColumnDividers
    private(set) var rows: CGFloat = 0.5
    private(set) var assignments: [pid_t: Int] = [:]
    private var manualAssignments: Set<pid_t> = []

    mutating func choose(_ preset: WindowGatherPreset, members: [pid_t]) {
        guard self.preset != preset else { return }
        self.preset = preset
        columnDividers = preset.defaultColumnDividers
        rows = 0.5
        assignments = assignments.filter { manualAssignments.contains($0.key) }
        reconcile(members)
    }

    mutating func setDivider(vertical: Bool, index: Int = 0, fraction: CGFloat, stageSize: CGSize) {
        guard fraction.isFinite else { return }
        if vertical {
            guard columnDividers.indices.contains(index) else { return }
            let maximumMinimum = 0.9 / CGFloat(columnDividers.count + 1)
            let minimum = min(maximumMinimum, max(0.18, 220 / max(1, stageSize.width)))
            let before = index > 0 ? columnDividers[index - 1] : 0
            let after = index + 1 < columnDividers.count ? columnDividers[index + 1] : 1
            // On a smaller display, preserve the other divider's position.
            let localMinimum = min(minimum, columnDividers[index] - before, after - columnDividers[index])
            columnDividers[index] = min(after - localMinimum, max(before + localMinimum, fraction))
        } else if preset.hasRowDivider {
            let minimum = min(0.45, max(0.18, 160 / max(1, stageSize.height)))
            rows = min(1 - minimum, max(minimum, fraction))
        }
    }

    mutating func reconcile(_ members: [pid_t]) {
        let pids = Set(members)
        let count = preset.regions.count
        assignments = assignments.filter { pids.contains($0.key) && (0..<count).contains($0.value) }
        manualAssignments.formIntersection(assignments.keys)
        var usage = Array(repeating: 0, count: count)
        for region in assignments.values { usage[region] += 1 }
        for pid in members where assignments[pid] == nil {
            let region = usage.indices.min { usage[$0] < usage[$1] } ?? 0
            assignments[pid] = region
            usage[region] += 1
        }
    }

    @discardableResult
    mutating func assign(_ pid: pid_t, to region: Int) -> Bool {
        guard assignments[pid] != nil, preset.regions.indices.contains(region) else { return false }
        assignments[pid] = region
        manualAssignments.insert(pid)
        return true
    }

    func region(for pid: pid_t) -> Int { assignments[pid] ?? 0 }

    /// Layout coordinates start at the upper left, like AX and the SwiftUI layout editor.
    func frames(in bounds: CGRect) -> [CGRect] {
        let edges = [bounds.minX] + columnDividers.map {
            min(bounds.maxX, max(bounds.minX, (bounds.minX + bounds.width * $0).rounded()))
        } + [bounds.maxX]
        let columns = zip(edges, edges.dropFirst()).map { left, right in
            CGRect(x: left, y: bounds.minY, width: right - left, height: bounds.height)
        }
        let y = min(bounds.maxY, max(bounds.minY, (bounds.minY + bounds.height * rows).rounded()))
        let top = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: y - bounds.minY)
        let bottom = CGRect(x: bounds.minX, y: y, width: bounds.width, height: bounds.maxY - y)
        switch preset {
        case .columns, .threeColumns: return columns
        case .rows: return [top, bottom]
        case .quadrants: return columns.map { $0.intersection(top) } + columns.map { $0.intersection(bottom) }
        }
    }
}

struct GatheredAppItem: Identifiable, Equatable, Sendable {
    let pid: pid_t
    let name: String
    let preferredTitle: String
    let windowID: CGWindowID?

    var id: pid_t { pid }
}

struct WindowGatherLocation: Hashable {
    let displayID: String
    let spaceID: Int?
}

struct WindowGatherGroup: Identifiable, Equatable {
    let id: UUID
    let number: Int
    let location: WindowGatherLocation
    var customFrame: CGRect?
    var mode: WindowGatherMode
    var layout: WindowGatherLayout
    private(set) var apps: [GatheredAppItem] = []
    private var focusOrder: [pid_t] = []

    var name: String { "分组 \(number)" }
    var activePID: pid_t? { focusOrder.last ?? apps.first?.pid }

    init(id: UUID, number: Int, location: WindowGatherLocation, customFrame: CGRect?,
         mode: WindowGatherMode, layout: WindowGatherLayout) {
        self.id = id
        self.number = number
        self.location = location
        self.customFrame = customFrame
        self.mode = mode
        self.layout = layout
    }

    mutating func replaceApps(with apps: [GatheredAppItem]) {
        var seen: Set<pid_t> = []
        self.apps = apps.filter { seen.insert($0.pid).inserted }
        focusOrder.removeAll { !seen.contains($0) }
        layout.reconcile(self.apps.map(\.pid))
    }

    mutating func bringToFront(_ pid: pid_t) {
        guard apps.contains(where: { $0.pid == pid }) else { return }
        focusOrder.removeAll { $0 == pid }
        focusOrder.append(pid)
    }

    func front(in region: Int) -> pid_t? {
        focusOrder.last { layout.region(for: $0) == region }
            ?? apps.first { layout.region(for: $0.pid) == region }?.pid
    }

    func frame(for pid: pid_t, in stage: CGRect) -> CGRect {
        mode == .maximized ? stage : layout.frames(in: stage)[layout.region(for: pid)]
    }
}

struct WindowGatherGroups {
    private(set) var groups: [WindowGatherGroup] = []
    private var nextNumber = 1

    func group(id: UUID) -> WindowGatherGroup? { groups.first { $0.id == id } }
    func owner(of pid: pid_t) -> WindowGatherGroup? { groups.first { $0.apps.contains { $0.pid == pid } } }

    func create(at location: WindowGatherLocation, customFrame: CGRect?,
                mode: WindowGatherMode, layout: WindowGatherLayout) -> WindowGatherGroup {
        WindowGatherGroup(id: UUID(), number: nextNumber, location: location, customFrame: customFrame,
                          mode: mode, layout: layout)
    }

    mutating func submit(_ group: WindowGatherGroup) {
        let pids = Set(group.apps.map(\.pid))
        for index in groups.indices where groups[index].id != group.id {
            let remaining = groups[index].apps.filter { !pids.contains($0.pid) }
            if remaining.count != groups[index].apps.count { groups[index].replaceApps(with: remaining) }
        }
        if let index = groups.firstIndex(where: { $0.id == group.id }) { groups[index] = group }
        else if !group.apps.isEmpty {
            groups.append(group)
            nextNumber += 1
        }
        groups.removeAll { $0.apps.isEmpty }
    }

    mutating func removeApp(_ pid: pid_t) {
        guard var group = owner(of: pid) else { return }
        group.replaceApps(with: group.apps.filter { $0.pid != pid })
        submit(group)
    }

    mutating func dissolve(_ id: UUID) { groups.removeAll { $0.id == id } }
    mutating func dissolveAll() { groups.removeAll() }
}
