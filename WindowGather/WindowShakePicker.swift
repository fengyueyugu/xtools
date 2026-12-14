import AppKit

@MainActor final class WindowShakePicker {
    private var panel: PickerPanel?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var timeout: Task<Void, Never>?
    private static let rowHeight: CGFloat = 50
    private static let headerHeight: CGFloat = 34
    private static let padding: CGFloat = 7

    var isVisible: Bool { panel?.isVisible == true }

    private func placement(for windowAXFrame: CGRect, count: Int) -> CGRect? {
        guard count > 0, !windowAXFrame.isEmpty, !windowAXFrame.isInfinite else { return nil }
        let displays = NSScreen.screens.compactMap(MenuBarDisplay.init(screen:))
        guard let index = WindowGatherGeometry.matchingDisplayIndex(
            forAXRect: windowAXFrame, displayAXBounds: displays.map(\.bounds)
        ) else { return nil }
        let display = displays[index]
        let stage = WindowGatherStage(display: display, dock: WindowDockGeometry.dockFrame())
        return Self.frame(for: windowAXFrame, count: count, display: display, usable: stage.usable)
    }

    func reposition(for windowAXFrame: CGRect, count: Int) {
        guard let panel, panel.isVisible, let frame = placement(for: windowAXFrame, count: count) else { return }
        panel.setFrameOrigin(frame.origin)
        resetTimeout()
    }

    func show(for windowAXFrame: CGRect, groups: [WindowGatherGroup],
              title: @escaping (WindowGatherGroup) -> String, choose: @escaping (UUID) -> Void) {
        close()
        guard let frame = placement(for: windowAXFrame, count: groups.count) else { return }

        let panel = PickerPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.title = "移入窗口分组"
        panel.identifier = NSUserInterfaceItemIdentifier("XToolsWindowShakePicker")
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.level = .popUpMenu
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let surface = NSVisualEffectView(frame: CGRect(origin: .zero, size: frame.size))
        surface.material = .popover
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 14
        surface.layer?.masksToBounds = true
        panel.contentView = surface

        let heading = NSTextField(labelWithString: panel.title)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.frame = CGRect(x: 16, y: frame.height - 28, width: frame.width - 32, height: 18)
        surface.addSubview(heading)

        let scroll = NSScrollView(frame: CGRect(x: Self.padding, y: Self.padding,
            width: frame.width - 2 * Self.padding, height: frame.height - Self.headerHeight - Self.padding))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let rows = FlippedList(frame: CGRect(x: 0, y: 0, width: scroll.contentSize.width,
                                             height: CGFloat(groups.count) * Self.rowHeight))
        rows.autoresizingMask = [.width]
        for (i, group) in groups.enumerated() {
            let id = group.id
            let layout = group.mode == .maximized ? "最大化" : "平铺到第一分区（\(group.layout.preset.regions[0])）"
            let button = DestinationButton(frame: CGRect(x: 0, y: CGFloat(i) * Self.rowHeight,
                width: rows.bounds.width, height: Self.rowHeight))
            button.configure(name: title(group), layout: layout, symbol: group.mode.symbol) { [weak self, weak panel] in
                guard let self, let panel, self.panel === panel, panel.isVisible else { return }
                self.close()
                choose(id)
            }
            rows.addSubview(button)
        }
        scroll.documentView = rows
        surface.addSubview(scroll)
        self.panel = panel
        panel.orderFrontRegardless()
        monitorDismissal()
        resetTimeout()
    }

    // Work in global top-left AX points until the final conversion. Some
    // secondary displays report a visible frame that includes the menu bar.
    static func frame(for window: CGRect, count: Int, display: MenuBarDisplay, usable: CGRect) -> CGRect? {
        let left = usable.minX + 6
        let top = max(usable.minY, display.bounds.minY + display.barHeight) + 6
        let right = usable.maxX - 6
        let bottom = usable.maxY - 6
        let width = min(326, right - left)
        let chrome = headerHeight + padding
        let height = min(chrome + CGFloat(min(count, 6)) * rowHeight, bottom - top)
        guard count > 0, width > 64, height > chrome else { return nil }
        let x = min(max(left, window.maxX - 12 - width), right - width)
        let y = min(max(top, window.minY + 12), bottom - height)
        return CGRect(origin: display.appKitPoint(CGPoint(x: x, y: y + height)),
                      size: CGSize(width: width, height: height))
    }

    func close() {
        timeout?.cancel()
        timeout = nil
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        panel?.close()
        panel = nil
    }

    private func resetTimeout() {
        timeout?.cancel()
        // Keep the dismissal path alive until close() removes both event monitors.
        timeout = Task {
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            self.close()
        }
    }

    private func monitorDismissal() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks.union(.keyDown)) { [weak self] event in
            if event.type != .keyDown || event.keyCode == 53 { self?.close() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks.union([.keyDown, .scrollWheel])) { [weak self] event in
            guard let self, let panel = self.panel else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 { self.close(); return nil }
            } else if event.window === panel {
                self.resetTimeout()
            } else if event.type != .scrollWheel {
                self.close()
            }
            return event
        }
    }
}

private final class PickerPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class FlippedList: NSView {
    override var isFlipped: Bool { true }
}

private final class DestinationButton: NSButton {
    private var choose: (() -> Void)?
    private var hoverArea: NSTrackingArea?
    private var hovered = false { didSet { needsDisplay = true } }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func configure(name: String, layout: String, symbol: String, choose: @escaping () -> Void) {
        self.choose = choose
        autoresizingMask = [.width]
        isBordered = false
        refusesFirstResponder = true
        setButtonType(.momentaryPushIn)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .medium))
        imagePosition = .imageLeading
        imageScaling = .scaleNone
        contentTintColor = .controlAccentColor
        alignment = .left
        cell?.usesSingleLineMode = false
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        paragraph.lineSpacing = 3
        paragraph.firstLineHeadIndent = 6
        let label = NSMutableAttributedString(string: name + "\n", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph
        ])
        label.append(NSAttributedString(string: layout, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph
        ]))
        attributedTitle = label
        setAccessibilityLabel(name + "，" + layout)
        toolTip = name + " · " + layout
        target = self
        action = #selector(selectGroup)
    }

    // NSButton tracks an entire press, so the release ending the shake cannot select a group.
    @objc private func selectGroup() { choose?() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        if hovered || isHighlighted {
            NSColor.controlAccentColor.withAlphaComponent(isHighlighted ? 0.23 : 0.12).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 8, yRadius: 8).fill()
        }
        super.draw(dirtyRect)
    }
}
