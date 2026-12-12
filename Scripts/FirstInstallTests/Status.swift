import AppKit

extension FirstInstallTests {
    static func status() {
        let name = "test.xtools.first.status." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = MenuBarPreferences(defaults: defaults)
        precondition(MenuBarPreferences.defaultChevrons(systemMajor: 26))
        precondition(!MenuBarPreferences.defaultChevrons(systemMajor: 27))
        preferences.setChevrons(true)
        let reload = MenuBarPreferences(defaults: defaults)
        precondition(reload.showChevrons)
        let glyph = XToolsStatusItem.icon(chevrons: true)
        precondition(glyph.isTemplate && glyph.size.width <= 18 && glyph.size.height <= 18)
        let off = XToolsStatusItem.icon(chevrons: false)
        precondition(glyph.tiffRepresentation != off.tiffRepresentation && glyph.tiffRepresentation != nil)
        // At mid-height the left tips have ink; near the upper arms the ink moves right.
        let bitmap = glyph.representations.compactMap { $0 as? NSBitmapImageRep }.first { $0.pixelsWide == 36 }!
        func alpha(_ x: Int, _ y: Int) -> CGFloat { bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0 }
        precondition(alpha(11, 18) > alpha(16, 18) && alpha(16, 12) > alpha(11, 12))
        var probe = NativeEntryCheck()
        precondition(!probe.needsTab)
        probe.accept(.systemArrow)
        probe.accept(.missing)
        precondition(!probe.needsTab && probe.confirmingAbsence)
        probe.accept(.systemArrow)
        precondition(!probe.needsTab && !probe.confirmingAbsence)
        probe.accept(.missing)
        probe.accept(.missing)
        precondition(probe.needsTab)
        probe.accept(.systemArrow)
        precondition(!probe.needsTab)
        probe.accept(.missing)
        probe.accept(.appIcon)
        precondition(!probe.needsTab)
        probe.accept(.unknown)
        precondition(!probe.needsTab)
        print("PASS: left chevrons, native overflow priority, two misses before fallback, immediate recovery")
        let display = MenuBarDisplay(id: "air", name: "Air", frame: CGRect(x: 0, y: 0, width: 1470, height: 956),
            visibleFrame: CGRect(x: 0, y: 60, width: 1470, height: 862),
            bounds: CGRect(x: 0, y: 0, width: 1470, height: 956), barHeight: 34,
            rightOfNotch: CGRect(x: 824, y: 922, width: 646, height: 34))
        func state(_ x: CGFloat, visible: Bool = true) -> StatusItemPresence {
            XToolsStatusItem.presence(visible: visible, frame: CGRect(x: x, y: 923, width: 22, height: 32), displays: [display])
        }
        precondition(state(910) == .registered && state(700) == .obscured && state(811) == .obscured)
        precondition(state(951, visible: false) == .hidden)
        precondition(XToolsStatusItem.presence(visible: true, frame: nil, displays: [display]) == .unconfirmed)
        // Real 1470pt display. AppKit kept isVisible=true even after recreating the item.
        let air = MenuBarDisplay(id: "builtin", name: "Built-in", frame: display.frame,
            visibleFrame: CGRect(x: 0, y: 65, width: 1470, height: 858), bounds: display.bounds, barHeight: 33,
            rightOfNotch: CGRect(x: 825, y: 924, width: 645, height: 32))
        let external = MenuBarDisplay(id: "external", name: "External", frame: CGRect(x: -1920, y: -360, width: 1920, height: 1080),
            visibleFrame: CGRect(x: -1920, y: -360, width: 1920, height: 1056),
            bounds: CGRect(x: -1920, y: 236, width: 1920, height: 1080), barHeight: 24, rightOfNotch: nil)
        let displays = [external, air]
        func fallback(x: CGFloat, visible: Bool = true, capturing: Bool = false) -> MenuBarDisplay? {
            let frame = CGRect(x: x, y: 923, width: 38, height: 33)
            let status = XToolsStatusItem.presence(visible: visible, frame: frame, displays: displays)
            return StatusOverflowLayout.display(for: frame, on: displays, presence: status,
                                                enabled: preferences.showOverflowTab, capturing: capturing)
        }
        precondition(fallback(x: 672) == air && fallback(x: 624) == air)
        precondition(fallback(x: 900) == nil && fallback(x: 672, visible: false) == nil)
        precondition(fallback(x: 672, capturing: true) == nil)
        precondition(StatusOverflowLayout.display(for: nil, on: displays, presence: .unconfirmed, enabled: true, capturing: false) == nil)
        let host = StatusOverflowLayout.appKitFrame(CGRect(x: 624, y: 0, width: 38, height: 33), displays: displays)
        precondition(host == CGRect(x: 624, y: 923, width: 38, height: 33))
        precondition(XToolsStatusItem.presence(visible: true, frame: host, displays: displays) == .obscured)
        precondition(StatusOverflowLayout.appKitFrame(CGRect(x: -300, y: 236, width: 32, height: 24), displays: displays)
            == CGRect(x: -300, y: 696, width: 32, height: 24))
        precondition(StatusOverflowLayout.display(for: nil, on: [air], presence: .unconfirmed, enabled: true,
                                                  capturing: false, settled: true) == air)
        precondition(StatusOverflowLayout.display(for: nil, on: [air], presence: .hidden, enabled: true,
                                                  capturing: false, settled: true) == nil)
        for target in displays {
            for position: CGFloat in [-0.1, 0, 0.5, 1, 2] {
                let frame = StatusOverflowLayout.frame(on: target, position: position)
                precondition(target.visibleFrame.contains(frame))
                precondition(frame.maxY <= target.frame.maxY - target.barHeight)
            }
        }
        preferences.saveTabPosition(0.75, on: air)
        preferences.setOverflowTab(false)
        precondition(fallback(x: 672) == nil)
        let restored = MenuBarPreferences(defaults: defaults)
        precondition(!restored.showOverflowTab && restored.tabPosition(on: air) == 0.75 && restored.tabPosition(on: external) == 0.5)
        print("PASS: overflow button, hidden and capture states, layout recovery, per-screen clamping and persistence")
        print("PASS: compact glyph, macOS 26/27 defaults, independent user preference, M2 Air notch, hidden and unconfirmed slots")
    }
}
