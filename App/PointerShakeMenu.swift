import AppKit

/// Only unpressed motion contributes. Keep roughly 60 samples per second
/// even for high-polling-rate mice.
struct PointerShakeGesture {
    private var shake = WindowShakeGesture(roundTrips: 6, within: 4)
    private var lastEvent = -TimeInterval.infinity
    private var lastSample = -TimeInterval.infinity

    mutating func observe(_ type: NSEvent.EventType, at point: CGPoint, time: TimeInterval, buttons: Int) -> Bool {
        guard type == .mouseMoved, buttons == 0, time.isFinite else {
            self = Self()
            return false
        }
        if time < lastEvent || time - lastEvent > 0.35 { self = Self() }
        lastEvent = time
        // Leave a little headroom for jitter in 60 Hz event timestamps.
        guard time - lastSample >= 0.016 else { return false }
        lastSample = time
        return shake.observe(origin: point, time: time)
    }
}

@MainActor final class PointerShakeMenu: NSObject {
    var canPresent: () -> Bool = { true }
    var isReviewing: () -> Bool = { false }
    var willPresent: (() -> Void)?
    var onCommand: ((XToolsCommand) -> Void)?

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var gesture = PointerShakeGesture()
    private var displayFrames: [CGRect] = []
    private var pending: Task<Void, Never>?
    private var tracking: NSMenu?

    func start() {
        guard globalMonitor == nil, localMonitor == nil else { return }
        updateDisplayFrames()
        let mask: NSEvent.EventTypeMask = [
            .mouseMoved, .scrollWheel,
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged
        ]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }
    }

    func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        cancel()
    }

    func cancel() {
        pending?.cancel()
        pending = nil
        gesture = PointerShakeGesture()
        tracking?.cancelTracking()
    }

    func updateDisplayFrames() {
        // App switches can update Dock or menu bar insets mid-shake. Only
        // reset if the global coordinate space itself has changed.
        let frames = NSScreen.screens.map(\.frame)
        guard frames != displayFrames else { return }
        displayFrames = frames
        cancel()
    }

    private func handle(_ event: NSEvent) {
        guard tracking == nil else { return }
        guard event.type == .mouseMoved, canPresent(), let point = event.cgEvent?.location else {
            cancel()
            return
        }
        guard gesture.observe(event.type, at: point, time: event.timestamp, buttons: NSEvent.pressedMouseButtons) else { return }
        // Leave AppKit's event monitor before entering the menu tracking loop.
        pending = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.pending = nil
            guard self.canPresent(), NSEvent.pressedMouseButtons == 0, NSApp.modalWindow == nil else { return }
            self.willPresent?()
            let menu = self.makeMenu(reviewing: self.isReviewing())
            let pointer = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }
            let anchor = screen.map { Self.anchor(near: pointer, size: menu.size, in: $0.visibleFrame) } ?? pointer
            self.tracking = menu
            menu.popUp(positioning: nil, at: anchor, in: nil)
            self.tracking = nil
        }
    }

    // AppKit scrolls a menu anchored too close to the bottom. Keep its top
    // corner beside the pointer and lift just enough to show every row.
    static func anchor(near pointer: CGPoint, size: CGSize, in visibleFrame: CGRect) -> CGPoint {
        let bounds = visibleFrame.insetBy(dx: 8, dy: 8)
        let right = pointer.x + 6
        let x = right + size.width <= bounds.maxX ? right : pointer.x - size.width - 6
        return CGPoint(x: max(bounds.minX, min(x, bounds.maxX - size.width)),
                       y: min(bounds.maxY, max(pointer.y, bounds.minY + size.height)))
    }

    func makeMenu(reviewing: Bool) -> NSMenu {
        let menu = NSMenu(title: "XTools")
        func add(_ kind: XToolsCommandKind, _ title: String, _ symbol: String) {
            let item = menu.addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            if #available(macOS 27.0, *) { item.preferredImageVisibility = .visible }
            item.representedObject = XToolsCommand(kind: kind)
        }
        add(.captureArea, "框选截图", "camera.viewfinder")
        add(.toggleRecording, reviewing ? "继续剪辑" : "录制视频", reviewing ? "scissors" : "record.circle")
        add(.scrollCapture, "滚动长截图", "rectangle.expand.vertical")
        add(.recognizeRegion, "屏幕取字 · OCR", "text.viewfinder")
        menu.addItem(.separator())
        add(.openShelf, "暂存架", "tray")
        add(.showFrontAppShortcuts, "当前应用快捷键", "command.square")
        menu.addItem(.separator())
        add(.quickActions, "更多操作…", "magnifyingglass")
        return menu
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? XToolsCommand, canPresent() else { return }
        onCommand?(command)
    }
}
