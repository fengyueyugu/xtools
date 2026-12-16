import AppKit

/// A transient layout gap while the native menu bar animates should not
/// produce a second button. An enabled native entry wins immediately.
struct NativeEntryCheck {
    private var missedOnce = false
    private(set) var entry: NativeMenuBarEntry = .unknown

    mutating func accept(_ sample: NativeMenuBarEntry) {
        if sample != .missing || missedOnce { entry = sample }
        missedOnce = sample == .missing
    }

    var confirmingAbsence: Bool { missedOnce && entry != .missing }
    var needsTab: Bool { entry == .missing }
}

/// The OS owns the order of status items. Keep this alternative below the bar,
/// without drawing on top of another app's icon or moving the user's items.
enum StatusOverflowLayout {
    static let size = CGSize(width: 38, height: 24)

    static func frame(on display: MenuBarDisplay, position: CGFloat) -> CGRect {
        let visible = display.visibleFrame
        let top = min(visible.maxY, display.frame.maxY - display.barHeight)
        let span = max(0, visible.width - size.width)
        let x = visible.minX + span * min(1, max(0, position))
        return CGRect(x: x.rounded(), y: (top - size.height).rounded(.down),
                      width: size.width, height: size.height)
    }

    static func appKitFrame(_ bounds: CGRect, displays: [MenuBarDisplay]) -> CGRect? {
        guard bounds.width > 1, bounds.height > 1, let display = displays.first(where: {
            $0.bar.contains(CGPoint(x: bounds.midX, y: bounds.midY))
        }) else { return nil }
        return CGRect(origin: display.appKitPoint(CGPoint(x: bounds.minX, y: bounds.maxY)), size: bounds.size)
    }

    static func display(for frame: CGRect?, on displays: [MenuBarDisplay],
                        presence: StatusItemPresence, enabled: Bool, capturing: Bool,
                        settled: Bool = false) -> MenuBarDisplay? {
        guard enabled, !capturing else { return nil }
        // The fallback itself must work without screen recording permission.
        if presence == .unconfirmed && settled { return displays.first }
        guard presence == .obscured, let frame else { return nil }
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        return displays.first { $0.frame.contains(middle) } ?? displays.first
    }
}

@MainActor final class StatusOverflowTab: NSPanel {
    private let button = OverflowButton()
    private var display: MenuBarDisplay?
    private let preferences: MenuBarPreferences
    var onClick: ((NSWindow, Bool) -> Void)?

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(preferences: MenuBarPreferences) {
        self.preferences = preferences
        super.init(contentRect: CGRect(origin: .zero, size: StatusOverflowLayout.size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        identifier = NSUserInterfaceItemIdentifier("XToolsStatusOverflow")
        title = "XTools 菜单栏备用按钮"
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        animationBehavior = .none
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .transient]
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = .white
        button.setAccessibilityLabel("XTools · \(MenuBarLabels.feature)")
        button.toolTip = "XTools · 点击打开\(MenuBarLabels.feature)，右键打开工具菜单，横向拖动调整位置"
        button.target = self
        button.action = #selector(openPanel)
        button.onMenu = { [weak self] in
            guard let self else { return }
            self.onClick?(self, true)
        }
        button.onDrag = { [weak self] x, finished in
            guard let self, let display = self.display else { return }
            let bounds = display.visibleFrame
            let fraction = (x - bounds.minX) / max(1, bounds.width - StatusOverflowLayout.size.width)
            self.setFrameOrigin(StatusOverflowLayout.frame(on: display, position: fraction).origin)
            if finished { self.preferences.saveTabPosition(fraction, on: display) }
        }
        contentView = button
    }

    @objc private func openPanel() { onClick?(self, false) }

    func show(on display: MenuBarDisplay, image: NSImage) {
        self.display = display
        button.image = image
        let target = StatusOverflowLayout.frame(on: display, position: preferences.tabPosition(on: display))
        if frame != target && !button.dragging { setFrame(target, display: true) }
        if !isVisible { orderFrontRegardless() }
    }
}

private final class OverflowButton: NSButton {
    private var grab: (mouse: CGFloat, origin: CGFloat)?
    private(set) var dragging = false
    var onDrag: ((CGFloat, Bool) -> Void)?
    var onMenu: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9)
        (isHighlighted ? NSColor.controlAccentColor : NSColor(white: 0.09, alpha: 0.92)).setFill()
        path.fill()
        super.draw(dirtyRect)
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if event.modifierFlags.contains(.control) { onMenu?(); return }
        grab = (NSEvent.mouseLocation.x, window.frame.minX)
        dragging = false
        highlight(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grab else { return }
        let delta = NSEvent.mouseLocation.x - grab.mouse
        guard dragging || abs(delta) >= 4 else { return }
        dragging = true
        onDrag?(grab.origin + delta, false)
    }

    override func mouseUp(with event: NSEvent) {
        guard let grab else { return }
        self.grab = nil
        highlight(false)
        if dragging {
            dragging = false
            onDrag?(grab.origin + NSEvent.mouseLocation.x - grab.mouse, true)
        } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
            _ = sendAction(action, to: target)
        }
    }

    override func rightMouseDown(with event: NSEvent) { onMenu?() }
}
