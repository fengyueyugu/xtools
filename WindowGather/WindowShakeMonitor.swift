import AppKit
import ApplicationServices

/// Observe the window being dragged, never the text or the pointer trajectory
/// alone. No event tap, polling when idle or input interception.
@MainActor final class WindowShakeMonitor {
    private struct Drag {
        let window: DragSourceWindow
        let app: NSRunningApplication
        let offset: CGPoint
        var gesture = WindowShakeGesture()
        var recognized = false
        var moved = false
        var lastSample = -Double.infinity
    }

    private let controller: WindowGatherController
    private let picker = WindowShakePicker()
    private var events: Any?
    private var timer: Timer?
    private var drag: Drag?
    private var presentation: Task<Void, Never>?
    var canPresent: () -> Bool = { true }
    var didMove: (() -> Void)?

    init(controller: WindowGatherController) { self.controller = controller }

    func start() {
        guard events == nil else { return }
        events = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) {
            [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
    }

    func stop() {
        if let events { NSEvent.removeMonitor(events) }
        events = nil
        cancel()
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        drag = nil
        presentation?.cancel()
        presentation = nil
        picker.close()
    }

    private var allowed: Bool {
        controller.isActive && !controller.isBusy && !controller.isPreviewingStage && canPresent()
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            cancel()
            guard allowed, AXIsProcessTrusted(), let cg = event.cgEvent else { return }
            let point = cg.location
            let number = CGWindowID(exactly: cg.getIntegerValueField(.mouseEventWindowUnderMousePointer)) ?? 0
            guard let source = DragSourceWindow.at(point, eventWindow: number), source.pid != getpid(),
                  let app = NSRunningApplication(processIdentifier: source.pid),
                  app.activationPolicy == .regular, !app.isTerminated else { return }
            var next = Drag(window: source, app: app,
                offset: CGPoint(x: point.x - source.frame.minX, y: point.y - source.frame.minY))
            _ = next.gesture.observe(origin: source.frame.origin, time: ProcessInfo.processInfo.systemUptime)
            drag = next
        case .leftMouseDragged:
            guard drag != nil else { return }
            sample()
            // Some window managers coalesce drag events during a native move.
            if timer == nil, drag != nil {
                let t = Timer(timeInterval: 1.0 / 50, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if NSEvent.pressedMouseButtons & 1 == 0 { self.end() }
                        else { self.sample() }
                    }
                }
                timer = t
                RunLoop.main.add(t, forMode: .common)
            }
        case .leftMouseUp:
            if drag != nil { end() }
        default: break
        }
    }

    private func sample() {
        guard var session = drag, !session.recognized else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - session.lastSample >= 0.012 else { return }
        session.lastSample = now
        guard allowed, !session.app.isTerminated, let rect = session.window.currentFrame(),
              abs(rect.width - session.window.frame.width) <= 2,
              abs(rect.height - session.window.frame.height) <= 2 else { cancel(); return }
        if !session.moved && rect.origin != session.window.frame.origin {
            session.moved = true
            didMove?()
        }
        session.recognized = session.gesture.observe(origin: rect.origin, time: now)
        drag = session
    }

    private func end() {
        timer?.invalidate()
        timer = nil
        guard let session = drag else { return }
        drag = nil
        guard session.moved else { return }
        // Let WindowServer commit the final position before anchoring the panel.
        presentation = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
            guard let self, self.allowed, AXIsProcessTrusted(), !session.app.isTerminated,
                  let rect = session.window.currentFrame(), rect.size == session.window.frame.size,
                  let cursor = CGEvent(source: nil)?.location else { return }
            var gesture = session.gesture
            guard session.recognized || gesture.observe(origin: rect.origin, time: ProcessInfo.processInfo.systemUptime),
                  hypot(cursor.x - rect.minX - session.offset.x, cursor.y - rect.minY - session.offset.y) <= 60 else { return }
            self.didMove?()
            let item = GatheredAppItem(pid: session.window.pid, name: session.app.localizedName ?? "应用",
                                       preferredTitle: "", windowID: session.window.id)
            self.picker.show(for: rect, groups: self.controller.groups, title: self.controller.title(for:)) {
                [weak self] id in
                guard let self, self.allowed, !session.app.isTerminated,
                      session.window.currentFrame() != nil else { return }
                self.controller.moveShakenWindow(item, to: id)
            }
        }
    }
}
