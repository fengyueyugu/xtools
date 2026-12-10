import AppKit
import SwiftUI

struct MenuBarDisplay: Identifiable, Equatable {
    let id: String
    let name: String
    let frame: CGRect
    let visibleFrame: CGRect
    let bounds: CGRect
    let barHeight: CGFloat
    let rightOfNotch: CGRect?

    var bar: CGRect { CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: barHeight + 3) }
    var statusArea: CGRect {
        CGRect(x: rightOfNotch?.minX ?? bounds.minX, y: bar.minY,
               width: bounds.maxX - (rightOfNotch?.minX ?? bounds.minX), height: bar.height)
    }
    var sizeLabel: String { "\(Int(frame.width)) × \(Int(frame.height)) 点" }

    func appKitPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: frame.minX + point.x - bounds.minX, y: frame.maxY - (point.y - bounds.minY))
    }
}

extension MenuBarDisplay {
    @MainActor init?(screen: NSScreen) {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        let displayID = number.uint32Value
        let stableID = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue()
        let topGap = screen.frame.maxY - screen.visibleFrame.maxY
        let barHeight = max(NSStatusBar.system.thickness, screen.safeAreaInsets.top, topGap <= 70 ? topGap : 0)
        self.init(id: stableID.map { CFUUIDCreateString(nil, $0) as String } ?? String(displayID),
                  name: screen.localizedName, frame: screen.frame, visibleFrame: screen.visibleFrame,
                  bounds: CGDisplayBounds(displayID), barHeight: barHeight,
                  rightOfNotch: screen.auxiliaryTopRightArea)
    }
}

enum MenuBarScope: String, CaseIterable, Codable {
    case hidden, all

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = value == "visible" ? .hidden : Self(rawValue: value) ?? .all
    }

    var title: String {
        switch self {
        case .hidden: "仅当前不可见"
        case .all: "全部图标"
        }
    }
}

struct MenuBarDisplaySettings: Codable, Equatable {
    var scope = MenuBarScope.all
    var replacesSystemOverflow = false

    private enum CodingKeys: String, CodingKey {
        case scope
        case replacesSystemOverflow = "followsSystemOverflow"
    }
}

@MainActor final class MenuBarPreferences: ObservableObject {
    private static let key = "menuBar.displaySettings"
    private let defaults: UserDefaults
    @Published private var settings: [String: MenuBarDisplaySettings]
    @Published private(set) var displays: [MenuBarDisplay] = []
    @Published private(set) var systemOverflowInputActive = false
    @Published var selectedDisplay: String?
    var onChange: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = defaults.data(forKey: Self.key).flatMap {
            try? JSONDecoder().decode([String: MenuBarDisplaySettings].self, from: $0)
        } ?? [:]
        refreshDisplays()
    }

    func refreshDisplays() {
        displays = NSScreen.screens.compactMap(MenuBarDisplay.init(screen:))
        if !displays.contains(where: { $0.id == selectedDisplay }) { selectedDisplay = displays.first?.id }
        onChange?()
    }

    func settings(for id: String) -> MenuBarDisplaySettings { settings[id] ?? MenuBarDisplaySettings() }

    func updateSystemOverflowInput(active: Bool) {
        if systemOverflowInputActive != active { systemOverflowInputActive = active }
    }

    func update(_ profile: MenuBarDisplaySettings, for id: String) {
        guard profile != settings(for: id) else { return }
        settings[id] = profile
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: Self.key) }
        onChange?()
    }

    func setScope(_ scope: MenuBarScope, for id: String) {
        var profile = settings(for: id)
        profile.scope = scope
        update(profile, for: id)
    }
}
