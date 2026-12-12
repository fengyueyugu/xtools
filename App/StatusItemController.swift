import AppKit

/// One native item for both actions. Its registration is independent of AX and icon count.
@MainActor final class XToolsStatusItem: NSObject {
    private let preferences: MenuBarPreferences
    private var item: NSStatusItem?
    private var recovery: Task<Void, Never>?
    private var visibility: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    private var recording = false
    private var showDot = false
    var clicked: ((NSStatusBarButton) -> Void)?

    init(_ preferences: MenuBarPreferences) {
        self.preferences = preferences
        super.init()
    }

    func start() {
        guard item == nil else { return }
        preferences.restoreEntry = { [weak self] in self?.replace(requested: true) }
        preferences.refreshEntry = { [weak self] in self?.refresh() }
        preferences.onGlyphChange = { [weak self] in self?.render() }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification,
                     NSWorkspace.didLaunchApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                if note.name == NSWorkspace.didLaunchApplicationNotification {
                    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                          let id = app.bundleIdentifier, MenuBarItems.systemHosts.contains(id) else { return }
                }
                Task { @MainActor in self?.refresh(afterHostChange: true) }
            })
        }
        replace(requested: false)
    }

    func stop() {
        for token in observers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        observers.removeAll()
        recovery?.cancel()
        visibility = nil
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    private func replace(requested: Bool, retry: Bool = true) {
        recovery?.cancel()
        visibility = nil
        if let item { NSStatusBar.system.removeStatusItem(item) }
        let next = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        next.autosaveName = "XTools.Primary"
        item = next
        if requested { next.isVisible = true }
        visibility = next.observe(\.isVisible, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.assess() }
        }
        render()
        verifyAttachment(retry: retry)
    }

    func setRecording(_ active: Bool, showIndicator: Bool) {
        recording = active
        showDot = active && showIndicator
        render()
    }

    private func render() {
        guard let item, let button = item.button else { return }
        let chevrons = preferences.showChevrons
        button.image = Self.icon(chevrons: chevrons)
        button.imagePosition = showDot ? .imageLeading : .imageOnly
        item.length = showDot ? NSStatusItem.variableLength : NSStatusItem.squareLength
        button.attributedTitle = showDot ? NSAttributedString(string: "●", attributes: [.foregroundColor: NSColor.systemRed])
                                         : NSAttributedString(string: "")
        button.toolTip = recording ? "XTools · 正在录制，右键停止" : "XTools · 点击展开菜单栏图标 · 右键打开工具菜单"
        button.setAccessibilityLabel(recording ? "XTools 正在录制视频" : "XTools · 展开菜单栏图标")
        button.target = self
        button.action = #selector(press(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.isEnabled = true
        button.needsDisplay = true
        assess()
    }

    @objc private func press(_ sender: NSStatusBarButton) { clicked?(sender) }

    func refresh(afterHostChange: Bool = false) {
        guard let item else { return }
        if item.button?.image == nil || item.button?.target !== self || afterHostChange { render() }
        assess()
        if afterHostChange || item.button == nil || item.button?.window == nil { verifyAttachment(retry: true) }
    }

    private func verifyAttachment(retry: Bool) {
        recovery?.cancel()
        recovery = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard let self, let item = self.item else { return }
            // A nil button or detached status bar is different from intentional hiding or lack of space.
            if retry && item.isVisible && (item.button == nil || item.statusBar == nil) {
                self.replace(requested: false, retry: false)
            } else {
                if item.button?.image == nil { self.render() }
                self.assess()
            }
        }
    }

    private func assess() {
        guard let item else { return }
        let frame = item.button.flatMap { button in
            button.window.map { $0.convertToScreen(button.convert(button.bounds, to: nil)) }
        }
        preferences.updatePresence(Self.presence(visible: item.isVisible, frame: frame, displays: preferences.displays))
    }

    static func presence(visible: Bool, frame: CGRect?, displays: [MenuBarDisplay]) -> StatusItemPresence {
        guard visible else { return .hidden }
        guard let frame, frame.width > 1, frame.height > 1 else { return .unconfirmed }
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        guard let screen = displays.first(where: { $0.frame.contains(middle) }) else { return .obscured }
        if let safe = screen.rightOfNotch, frame.minX < safe.minX - 1 { return .obscured }
        if frame.maxX > screen.frame.maxX + 1 || frame.minX < screen.frame.minX - 1 { return .obscured }
        return .registered
    }

    private static let standard = drawIcon(chevrons: false)
    private static let compact = drawIcon(chevrons: true)
    static func icon(chevrons: Bool) -> NSImage { chevrons ? compact : standard }

    // Supply materialized 1×/2× template pixels even when the menu bar is hosted in another process.
    private static func drawIcon(chevrons: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size)
        for factor in [1, 2] {
            let pixels = 18 * factor
            guard let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            ctx.scaleBy(x: CGFloat(factor), y: CGFloat(factor))
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
            ctx.setLineWidth(chevrons ? 2.3 : 3)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            for (x, y, dx, dy) in [(2.0, 2.0, 1.0, 1.0), (16, 2, -1, 1), (2, 16, 1, -1), (16, 16, -1, -1)] {
                ctx.move(to: CGPoint(x: x + dx * 4, y: y))
                ctx.addLine(to: CGPoint(x: x, y: y))
                ctx.addLine(to: CGPoint(x: x, y: y + dy * 4))
            }
            ctx.strokePath()
            if chevrons {
                ctx.setLineWidth(1.75)
                for x in [5.5, 9.8] {
                    ctx.move(to: CGPoint(x: x, y: 6))
                    ctx.addLine(to: CGPoint(x: x + 2.9, y: 9))
                    ctx.addLine(to: CGPoint(x: x, y: 12))
                }
                ctx.strokePath()
            }
            if let bitmap = ctx.makeImage() {
                let rep = NSBitmapImageRep(cgImage: bitmap)
                rep.size = size
                image.addRepresentation(rep)
            }
        }
        guard !image.representations.isEmpty else { return Brand.mark(size: 17, template: true) }
        image.isTemplate = true
        return image
    }
}
