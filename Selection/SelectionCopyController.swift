import AppKit
import ApplicationServices
import Carbon.HIToolbox

// The system services are replaceable by an isolated AX source and named pasteboard in integration tests.
private struct SelectionRuntime {
    var read = SelectionReader.read
    var frontPID: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var frontBundle: () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    var authorized: () -> Bool = { AXIsProcessTrusted() && !IsSecureEventInputEnabled() }
    var normalBoard: () -> NSPasteboard = { .general }
}

/// The window under the initial press must still be under the release point.
/// AppKit can deliver the mouse-up before the window's final move notification.
struct DragSourceWindow: Equatable {
    let pid: pid_t
    let id: CGWindowID
    let frame: CGRect

    static func at(_ point: CGPoint, pid: pid_t? = nil, eventWindow: CGWindowID = 0) -> Self? {
        let options: CGWindowListOption = eventWindow == 0 ? [.optionOnScreenOnly, .excludeDesktopElements] : .optionIncludingWindow
        guard let rows = CGWindowListCopyWindowInfo(options, eventWindow) as? [[String: Any]] else { return nil }
        for row in rows {
            guard row[kCGWindowLayer as String] as? Int == 0,
                  let raw = row[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: raw), bounds.contains(point) else { continue }
            guard let owner = row[kCGWindowOwnerPID as String] as? pid_t, pid == nil || owner == pid,
                  let number = row[kCGWindowNumber as String] as? CGWindowID else { return nil }
            return Self(pid: owner, id: number, frame: bounds)
        }
        return nil
    }

    func currentFrame() -> CGRect? {
        guard let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let row = rows.first, row[kCGWindowNumber as String] as? CGWindowID == id,
              row[kCGWindowOwnerPID as String] as? pid_t == pid,
              let raw = row[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: raw), !rect.isEmpty else { return nil }
        return rect
    }
}

private enum SelectionResult {
    case copied, verified, dictionary, changed, unavailable, failed, verificationEnded, superseded, noNativeText

    var success: Bool { self == .copied || self == .verified || self == .dictionary }
    var message: String {
        switch self {
        case .copied: return "已复制"
        case .verified: return "验证板已写入"
        case .dictionary: return "已打开词典"
        case .changed: return "选区已变化"
        case .unavailable: return "无法复核选区"
        case .failed: return "操作失败"
        case .verificationEnded: return "验证状态已变化"
        case .superseded: return "已保留较新的复制"
        case .noNativeText: return "应用未复制文字"
        }
    }
}

/// Main-thread controller for the selection copy panel. The host owns the AX permission UI.
final class SelectionCopyController: NSObject {
    var onOutcome: ((String) -> Void)?
    private var copySourceName: String?
    private enum Phase { case observing, committing, receipt }
    private var phase = Phase.observing
    private let runtime: SelectionRuntime

    override init() { runtime = SelectionRuntime(); super.init() }
    fileprivate init(runtime: SelectionRuntime) { self.runtime = runtime; super.init() }

    private var enabled = false
    private var pid: pid_t = 0
    private var workspaceTokens: [NSObjectProtocol] = []
    private var ruleToken: NSObjectProtocol?
    private var monitor: Any?
    private var observer: AXObserver?
    private var mouseDown: NSPoint?
    private var pressedWindow: DragSourceWindow?
    private var lastDragCheck = -Double.infinity
    private var keyboardSelectionUntil = -Double.infinity
    private var version: UInt64 = 0
    private var delay: DispatchWorkItem?
    private var pending: Request?
    private var busy = false
    private var displayed: SelectionSnapshot?
    private var nativeSelection: NativeSelectionCopy?
    private var pressCheck: SelectionPressCheck<SelectionSnapshot?>?
    private var nativePress: SelectionPressCheck<NativeSelectionCopy.Outcome?>?
    private var displayedVerificationID: UUID?
    private var panelStyle: SelectionStyle?
    private var panel: SelectionPanel?
    private var expiry: DispatchWorkItem?

    private struct Request {
        let version: UInt64
        let verificationID: UUID?
        let pid: pid_t
        let hint: AXUIElement?
        let mouse: CGPoint?
        let desktopTop: CGFloat
        let copy: SelectionSnapshot?
        let action: SelectionAction
        var press: SelectionPressCheck<SelectionSnapshot?>?
        var boardGeneration: Int?
        var pointerWindow: DragSourceWindow?
    }

    func setEnabled(_ newValue: Bool) {
        precondition(Thread.isMainThread)
        enabled = newValue
        if !enabled {
            if SelectionCompatibility.shared.active != nil { SelectionCompatibility.shared.cancel() }
            let center = NSWorkspace.shared.notificationCenter
            workspaceTokens.forEach(center.removeObserver)
            workspaceTokens.removeAll()
            if let ruleToken { NotificationCenter.default.removeObserver(ruleToken) }
            ruleToken = nil
            detach()
            return
        }
        if workspaceTokens.isEmpty {
            ruleToken = NotificationCenter.default.addObserver(forName: SelectionRules.changed, object: nil, queue: .main) { [weak self] notice in
                guard let rules = notice.object as? SelectionRules, rules === SelectionRules.shared else { return }
                self?.attach(force: true)
            }
            let center = NSWorkspace.shared.notificationCenter
            workspaceTokens.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                object: nil, queue: .main) { [weak self] _ in self?.attach(force: false, preservingCopy: true) })
            for name in [NSWorkspace.didWakeNotification,
                         NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
                workspaceTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    self?.attach(force: true)
                })
            }
            for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
                workspaceTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    self?.detach()
                })
            }
        }
        attach(force: false)
    }

    private func attach(force: Bool, preservingCopy: Bool = false) {
        guard enabled, AXIsProcessTrusted(),
              let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            detach(preservingCopy: preservingCopy)
            return
        }
        if let id = front.bundleIdentifier, SelectionRules.shared.paused(id), SelectionCompatibility.shared.active == nil {
            detach(preservingCopy: preservingCopy)
            return
        }
        if pid == front.processIdentifier && !force { return }
        detach(preservingCopy: preservingCopy)
        pid = front.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var next: AXObserver?
        if AXObserverCreate(pid, { _, element, name, context in
            guard let context else { return }
            let controller = Unmanaged<SelectionCopyController>.fromOpaque(context).takeUnretainedValue()
            controller.received(element, name as String)
        }, &next) == .success, let next {
            observer = next
            let reference = Unmanaged.passUnretained(self).toOpaque()
            for name in [kAXSelectedTextChangedNotification, kAXFocusedUIElementChangedNotification,
                         kAXFocusedWindowChangedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification] {
                AXObserverAddNotification(next, app, name as CFString, reference)
            }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(next), .commonModes)
        }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .scrollWheel, .keyDown]
        monitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.received(event)
        }
    }

    private func detach(preservingCopy: Bool = false) {
        if !(preservingCopy && phase == .committing) { invalidate() }
        mouseDown = nil
        pressedWindow = nil
        keyboardSelectionUntil = -.infinity
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
        pid = 0
    }

    deinit {
        setEnabled(false)
    }

    private func received(_ element: AXUIElement, _ name: String) {
        // A click owns its recheck until it completes. Background AX notifications can
        // describe the very selection being copied; the fresh read below detects real changes.
        guard phase == .observing else { return }
        if panel?.isTrackingPress == true {
            nativePress = nil
            pressCheck = nil // A source notification after down requires a fresh release check.
            return
        }
        if name == kAXSelectedTextChangedNotification {
            // Caret motion, composition and editor redraws also emit this
            // notification. Only a recent selection key may refine a read.
            guard ProcessInfo.processInfo.systemUptime <= keyboardSelectionUntil,
                  mouseDown == nil, NSEvent.pressedMouseButtons & 1 == 0 else { return }
            schedule(hint: element, mouse: nil)
        } else {
            keyboardSelectionUntil = -.infinity
            if name == kAXWindowMovedNotification || name == kAXWindowResizedNotification {
                mouseDown = nil
                pressedWindow = nil
            }
            invalidate()
        }
    }

    static func mouseLocation(for event: NSEvent, desktopTop: CGFloat) -> NSPoint {
        if let position = event.cgEvent?.location {
            return NSPoint(x: position.x, y: desktopTop - position.y)
        }
        if let window = event.window { return window.convertPoint(toScreen: event.locationInWindow) }
        return event.locationInWindow
    }

    private func received(_ event: NSEvent) {
        guard phase != .committing else { return }
        if event.type == .leftMouseDragged {
            let now = ProcessInfo.processInfo.systemUptime
            guard let pressedWindow, now - lastDragCheck >= 0.045 else { return }
            lastDragCheck = now
            // The window may be back at exactly its original location by mouse-up.
            if pressedWindow.currentFrame() != pressedWindow.frame {
                mouseDown = nil
                self.pressedWindow = nil
                invalidate()
            }
            return
        }
        if event.type == .keyDown {
            mouseDown = nil
            pressedWindow = nil
            keyboardSelectionUntil = -.infinity
            // Inspect only the selection shortcuts. Never read typed characters.
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            let code = Int(event.keyCode)
            let selecting = (flags == .command && code == kVK_ANSI_A) ||
                (flags.contains(.shift) && [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
                    kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown].contains(code))
            if selecting, (UserDefaults.standard.string(forKey: "selection.direction") ?? "any") == "any" {
                keyboardSelectionUntil = ProcessInfo.processInfo.systemUptime + 0.45
                schedule(hint: nil, mouse: nil, modifiers: event.modifierFlags)
            } else if displayed != nil || nativeSelection != nil || pending != nil || busy || delay != nil || expiry != nil {
                invalidate()
            }
            return
        }
        guard let desktop = NSScreen.screens.first else { return }
        let position = Self.mouseLocation(for: event, desktopTop: desktop.frame.maxY)
        keyboardSelectionUntil = -.infinity
        if event.type == .leftMouseDown || event.type == .leftMouseUp,
           let panel, panel.isVisible, panel.frame.contains(position) {
            mouseDown = nil
            pressedWindow = nil
            return
        }
        switch event.type {
        case .leftMouseDown:
            invalidate()
            mouseDown = position
            let point = CGPoint(x: position.x, y: desktop.frame.maxY - position.y)
            let number = event.cgEvent?.getIntegerValueField(.mouseEventWindowUnderMousePointer) ?? 0
            lastDragCheck = -.infinity
            pressedWindow = DragSourceWindow.at(point, pid: pid, eventWindow: CGWindowID(exactly: number) ?? 0)
        case .leftMouseUp:
            let start = mouseDown
            mouseDown = nil
            defer { pressedWindow = nil }
            let end = position
            let dragged = start.map { hypot(end.x - $0.x, end.y - $0.y) >= 3 } ?? false
            let direction = UserDefaults.standard.string(forKey: "selection.direction") ?? "any"
            if direction != "any" {
                guard dragged, let start, (direction == "right" ? end.x - start.x >= 3 : start.x - end.x >= 3) else { return }
            }
            if dragged || event.clickCount >= 2 || event.modifierFlags.contains(.shift) {
                schedule(hint: nil, mouse: end, modifiers: event.modifierFlags)
            }
        case .rightMouseDown, .scrollWheel:
            mouseDown = nil
            pressedWindow = nil
            if displayed != nil || nativeSelection != nil || pending != nil || busy || delay != nil { invalidate() }
        default:
            break
        }
    }

    private func invalidate(hidePanel: Bool = true) {
        version &+= 1
        delay?.cancel()
        delay = nil
        pending = nil
        expiry?.cancel()
        expiry = nil
        displayed = nil
        nativeSelection = nil
        pressCheck = nil
        nativePress = nil
        displayedVerificationID = nil
        phase = .observing
        if hidePanel { panel?.orderOut(nil) }
    }

    func cancelWindowDrag() {
        guard enabled, phase == .observing else { return }
        mouseDown = nil
        pressedWindow = nil
        keyboardSelectionUntil = -.infinity
        invalidate()
    }

    private func schedule(hint: AXUIElement?, mouse: CGPoint?, copy: SelectionSnapshot? = nil, action: SelectionAction = .copy,
                          modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        if copy == nil, SelectionCompatibility.shared.active == nil,
           !SelectionRules.shared.allows(runtime.frontBundle(), modifiers: modifiers) {
            invalidate()
            return
        }
        let preflight = copy == nil ? nil : pressCheck.flatMap { ProcessInfo.processInfo.systemUptime - $0.started < 0.5 ? $0 : nil }
        invalidate(hidePanel: copy == nil)
        let verification = SelectionCompatibility.shared.active
        guard enabled, pid > 0, let desktop = NSScreen.screens.first,
              verification == nil || runtime.frontBundle() == verification?.surface.bundleID else {
            if copy != nil {
                if let verification { SelectionCompatibility.shared.recheckFailed(in: verification.id) }
                finish(.unavailable)
            }
            return
        }
        var request = Request(version: version, verificationID: verification?.id, pid: pid, hint: hint, mouse: mouse,
                              desktopTop: desktop.frame.maxY, copy: copy, action: action, press: preflight)
        if mouse != nil { request.pointerWindow = pressedWindow }
        if copy != nil {
            if verification == nil && action != .dictionary { request.boardGeneration = runtime.normalBoard().changeCount }
            phase = .committing
            if let preflight, preflight.ready(within: 20) {
                complete(request, selection: preflight.result())
                return
            }
            panel?.showFeedback("正在处理", symbol: "ellipsis", color: .secondaryLabelColor)
            pending = request
            beginNext()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, request.version == self.version else { return }
            self.delay = nil
            self.pending = request
            self.beginNext()
        }
        delay = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.075, execute: work)
    }

    /// Allow one AX query in flight and retain only the latest pending request.
    private func beginNext() {
        guard !busy, let request = pending else { return }
        pending = nil
        busy = true
        let hit = request.mouse.map { CGPoint(x: $0.x, y: request.desktopTop - $0.y) }
        let read = runtime.read
        let allowNative = hit != nil && request.verificationID == nil && NativeSelectionCopy.supports(bundleID: runtime.frontBundle())
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let selection: SelectionSnapshot?
            let stable = hit.map { point in
                guard let start = request.pointerWindow else { return false }
                return DragSourceWindow.at(point, pid: request.pid) == start
            } ?? true
            if let press = request.press { selection = press.result() }
            else { selection = stable ? read(request.pid, request.hint, hit, request.copy) : nil }
            // Web content can retain an old DOM/AX range after the user selects new
            // text in a canvas. Its own Copy command resolves the active selection.
            let native = stable && allowNative ? hit.flatMap { NativeSelectionCopy.candidate(pid: request.pid, point: $0) } : nil
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if stable, request.version == self.version, self.enabled {
                    self.complete(request, selection: selection, native: native)
                }
                self.beginNext()
            }
        }
    }

    private func complete(_ request: Request, selection: SelectionSnapshot?, native: NativeSelectionCopy? = nil) {
        let check = SelectionCompatibility.shared
        guard request.verificationID == check.active?.id else {
            if request.copy != nil { finish(.verificationEnded) }
            return
        }
        let acceptedCopy = request.copy != nil && request.verificationID == nil && request.action != .dictionary
        guard runtime.authorized(), acceptedCopy || runtime.frontPID() == request.pid else {
            if request.copy != nil { finish(.unavailable) }
            return
        }
        if let native, let mouse = request.mouse {
            nativeSelection = native
            let hit = CGPoint(x: mouse.x, y: request.desktopTop - mouse.y)
            if let selection, let bounds = selection.bounds, bounds.insetBy(dx: -14, dy: -14).contains(hit) {
                present(selection, mouse: mouse, desktopTop: request.desktopTop)
            } else {
                presentToolbar(near: mouse, style: SelectionStyle(copyOnly: true))
            }
            return
        }
        guard let selection else {
            if request.copy != nil {
                if let id = request.verificationID { check.recheckFailed(in: id) }
                finish(.unavailable)
            } else if request.mouse != nil, request.verificationID == nil, NativeSelectionCopy.supports(bundleID: runtime.frontBundle()) {
                let source = NSRunningApplication(processIdentifier: request.pid)?.localizedName ?? "来源应用"
                onOutcome?(source + " · 此处未取得可复制的选区")
            }
            return
        }
        if let original = request.copy {
            if let runID = request.verificationID {
                var result = SelectionResult.changed
                let accepted = check.receive(selection.text, bundle: runtime.frontBundle()) { board in
                    result = selection.copyIfUnchanged(since: original, to: board)
                }
                if !accepted { check.recheckFailed(in: runID) }
                finish(accepted && result == .copied ? .verified : result)
            } else {
                let board = runtime.normalBoard()
                if let change = request.boardGeneration, board.changeCount != change { finish(.superseded); return }
                finish(selection.copyIfUnchanged(since: original, to: board, action: request.action))
            }
        } else if request.verificationID == nil || check.receive(selection.text, bundle: runtime.frontBundle()) {
            if let mouse = request.mouse, let bounds = selection.bounds,
               !bounds.insetBy(dx: -14, dy: -14).contains(CGPoint(x: mouse.x, y: request.desktopTop - mouse.y)) {
                return
            }
            present(selection, mouse: request.mouse, desktopTop: request.desktopTop)
        }
    }

    private func finish(_ result: SelectionResult) {
        phase = .receipt
        displayed = nil
        nativeSelection = nil
        pressCheck = nil
        nativePress = nil
        displayedVerificationID = nil
        panel?.showFeedback(for: result)
        if let name = copySourceName {
            onOutcome?(name + " · " + (result == .copied ? "已复制到系统剪贴板" : result.message))
        }
        expiry?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.invalidate() }
        expiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (result.success ? 0.65 : 1.3), execute: work)
    }

    private func present(_ selection: SelectionSnapshot, mouse: CGPoint?, desktopTop: CGFloat) {
        let point: CGPoint
        if let mouse { point = mouse }
        else if let rect = selection.bounds {
            point = CGPoint(x: rect.midX, y: desktopTop - rect.minY)
        } else {
            point = NSEvent.mouseLocation
        }
        let style = SelectionStyle(verification: SelectionCompatibility.shared.active != nil)
        displayed = selection
        displayedVerificationID = SelectionCompatibility.shared.active?.id
        presentToolbar(near: point, style: style)
    }

    private func presentToolbar(near point: CGPoint, style: SelectionStyle) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return }
        if panelStyle != style { panel?.orderOut(nil); panel = nil; panelStyle = style }
        let panel = self.panel ?? SelectionPanel(target: self, action: #selector(copySelection(_:)), style: style)
        self.panel = panel
        if !style.verification, let bundle = runtime.frontBundle() {
            panel.configureRules(bundle: bundle, name: NSRunningApplication(processIdentifier: pid)?.localizedName ?? bundle)
        }
        panel.onPress = { [weak self] tracking, tag in
            guard let self else { return }
            if tracking, let nativeSelection, tag == SelectionAction.copy.rawValue { nativePress = nativeSelection.prepare() }
            else if tracking { prepareCopy() }
            else { pressCheck = nil; nativePress = nil }
        }
        panel.present(near: point, within: screen.visibleFrame)
        let work = DispatchWorkItem { [weak self] in self?.invalidate() }
        expiry = work
        let duration = UserDefaults.standard.object(forKey: "selection.duration") as? Int ?? 8
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(min(12, max(3, duration))), execute: work)
    }

    private func prepareCopy() {
        guard phase == .observing, let original = displayed, runtime.frontPID() == original.pid, runtime.authorized() else { return }
        let read = runtime.read
        pressCheck = SelectionPressCheck { read(original.pid, original.element, nil, original) }
    }

    @objc private func copySelection(_ button: NSButton) {
        copySourceName = NSRunningApplication(processIdentifier: pid)?.localizedName
        if let native = nativeSelection, button.tag == SelectionAction.copy.rawValue, phase == .observing {
            guard runtime.authorized(), SelectionCompatibility.shared.active == nil else { finish(.unavailable); return }
            let prepared = nativePress
            invalidate(hidePanel: false)
            phase = .committing
            let generation = version
            panel?.showFeedback("正在复制", symbol: "ellipsis", color: .secondaryLabelColor)
            native.perform(prepared: prepared, isCurrent: { [weak self] in
                guard let self else { return false }
                return enabled && phase == .committing && version == generation
            }) { [weak self] outcome in
                guard let self, enabled, version == generation else { return }
                switch outcome {
                case .copied: finish(.copied)
                case .sourceChanged: finish(.changed)
                case .unavailable: finish(.unavailable)
                case .noText: finish(.noNativeText)
                }
            }
            return
        }
        guard phase == .observing, let displayed else { return }
        guard displayedVerificationID == SelectionCompatibility.shared.active?.id else { finish(.verificationEnded); return }
        guard runtime.frontPID() == displayed.pid, runtime.authorized() else { finish(.unavailable); return }
        schedule(hint: displayed.element, mouse: nil, copy: displayed, action: SelectionAction(rawValue: button.tag) ?? .copy)
    }
}

private struct SelectionSnapshot {
    let pid: pid_t
    let element: AXUIElement
    let focus: AXUIElement?
    let text: String
    let range: CFRange?
    let marker: CFTypeRef?
    let bounds: CGRect?
    var sourceHit: SelectionHit? = nil

    @discardableResult
    func copyIfUnchanged(since original: Self, to board: NSPasteboard, action: SelectionAction = .copy) -> SelectionResult {
        guard matches(original) else { return .changed }
        return action.perform(on: text, to: board)
    }

    private func matches(_ other: Self) -> Bool {
        guard pid == other.pid, CFEqual(element, other.element), text == other.text,
              range?.location == other.range?.location, range?.length == other.range?.length
        else { return false }
        switch (focus, other.focus) {
        case (nil, nil): break
        case let (lhs?, rhs?) where CFEqual(lhs, rhs): break
        default: return false
        }
        // A concrete range and the same text in the same source identify the selection;
        // WebKit may regenerate its additional opaque marker objects between AX reads.
        if range != nil { return true }
        switch (marker, other.marker) {
        case (nil, nil): return true
        case let (lhs?, rhs?): return CFEqual(lhs, rhs)
        default: return false
        }
    }
}

private extension SelectionAction {
    func perform(on text: String, to board: NSPasteboard, didCopy: ((String) -> Void)? = nil) -> SelectionResult {
        let output: String
        switch self {
        case .copy: output = text
        case .uppercase: output = text.uppercased()
        case .lowercase: output = text.lowercased()
        case .dictionary:
            var link = URLComponents()
            link.scheme = "dict"
            link.host = ""
            link.path = "/" + text
            guard let url = link.url, NSWorkspace.shared.open(url) else { return .failed }
            return .dictionary
        }
        let item = NSPasteboardItem()
        guard item.setString(output, forType: .string) else { return .failed }
        board.clearContents()
        guard board.writeObjects([item]), board.string(forType: .string) == output else { return .failed }
        didCopy?(output)
        return .copied
    }
}

/// The settings sample supplies its own text view. Only external applications use the AX reader.
final class SelectionPracticePresenter: NSObject {
    var onCopied: ((String) -> Void)?
    private let board: NSPasteboard
    private weak var source: NSTextView?
    private var range: NSRange?
    private var text: String?
    private var panel: SelectionPanel?
    private var expiry: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []

    init(board: NSPasteboard = .general) {
        self.board = board
        super.init()
    }

    func present(in source: NSTextView, near screenPoint: NSPoint? = nil) {
        dismiss()
        guard let selection = Self.currentSelection(in: source), let window = source.window else { return }
        let visible = window.convertToScreen(source.convert(source.visibleRect, to: nil))
        guard !visible.isEmpty else { return }
        let point: NSPoint
        if let screenPoint, visible.contains(screenPoint) {
            point = screenPoint
        } else {
            let rect = source.firstRect(forCharacterRange: selection.range, actualRange: nil).intersection(visible)
            guard !rect.isNull, !rect.isEmpty else { return }
            point = NSPoint(x: rect.midX, y: rect.maxY)
        }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return }
        self.source = source
        range = selection.range
        text = selection.text
        let popup = SelectionPanel(target: self, action: #selector(activate(_:)), style: SelectionStyle())
        panel = popup
        window.addChildWindow(popup, ordered: .above)
        popup.present(near: point, within: screen.visibleFrame)
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            dismiss(on: name, from: window)
        }
        var ancestor = source.superview
        while let view = ancestor {
            if let clip = view as? NSClipView {
                dismiss(on: NSView.boundsDidChangeNotification, from: clip)
            }
            if let scroll = view as? NSScrollView, !scroll.contentView.postsBoundsChangedNotifications {
                dismiss(on: NSScrollView.willStartLiveScrollNotification, from: scroll)
            }
            ancestor = view.superview
        }
        let duration = UserDefaults.standard.object(forKey: "selection.duration") as? Int ?? 8
        expire(after: Double(min(12, max(3, duration))))
    }

    private static func currentSelection(in source: NSTextView) -> (range: NSRange, text: String)? {
        guard let window = source.window, window.isKeyWindow, window.firstResponder === source,
              source.isSelectable, !source.isFieldEditor, !source.isHiddenOrHasHiddenAncestor,
              source.selectedRanges.count == 1 else { return nil }
        let range = source.selectedRange()
        let content = source.string as NSString
        guard range.location != NSNotFound, range.location >= 0, range.location <= content.length,
              range.length > 0, range.length <= content.length - range.location else { return nil }
        return (range, content.substring(with: range))
    }

    @objc private func activate(_ sender: NSButton) {
        guard let panel, panel.isVisible, sender.window === panel, let range, let text, let source,
              source.window === panel.parent, let action = SelectionAction(rawValue: sender.tag) else { return }
        var copied: String?
        let result: SelectionResult
        if let current = Self.currentSelection(in: source), current.range == range, current.text == text {
            result = action.perform(on: text, to: board) { copied = $0 }
        } else {
            result = .changed
        }
        self.range = nil
        self.text = nil
        panel.showFeedback(for: result)
        expire(after: result.success ? 0.65 : 1.3)
        if let copied { onCopied?(copied) }
    }

    private func expire(after seconds: TimeInterval) {
        expiry?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        expiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func dismiss(on notification: Notification.Name, from object: NSObject) {
        observers.append(NotificationCenter.default.addObserver(forName: notification, object: object, queue: .main) { [weak self] _ in
            self?.dismiss()
        })
    }

    func dismiss() {
        expiry?.cancel()
        expiry = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        if let panel {
            panel.orderOut(nil)
            panel.parent?.removeChildWindow(panel)
        }
        panel = nil
        source = nil
        range = nil
        text = nil
    }

    deinit { dismiss() }
}

private enum SelectionOrigin {
    case found(AXUIElement)
    case absent
    case failed

    init(status: AXError, value: CFTypeRef?) {
        switch status {
        case .success:
            guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
                self = .failed
                return
            }
            self = .found(value as! AXUIElement)
        case .attributeUnsupported, .noValue, .notImplemented:
            self = .absent
        default:
            self = .failed
        }
    }

    var element: AXUIElement? {
        if case .found(let element) = self { return element }
        return nil
    }
}

private struct SelectionHit {
    let point: CGPoint
    let element: AXUIElement

    static func resolve(at point: CGPoint?, previous: Self?,
                        lookup: (CGPoint) -> SelectionOrigin) -> (origin: SelectionOrigin, captured: Self?) {
        // Clicking our floating panel moves the pointer away from the source.
        // Re-hit-test its original AX screen coordinate before reading the selection again.
        guard let point = previous?.point ?? point else { return (.absent, nil) }
        let origin = lookup(point)
        if let previous {
            guard case .found(let current) = origin, CFEqual(previous.element, current) else {
                return (.failed, nil)
            }
        }
        return (origin, origin.element.map { SelectionHit(point: point, element: $0) })
    }
}

private enum SelectionReader {
    static func read(pid: pid_t, hint: AXUIElement?, hit: CGPoint?,
                     previous: SelectionSnapshot?) -> SelectionSnapshot? {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var focusedValue: CFTypeRef?
        let focusStatus = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focusedValue)
        let focus = SelectionOrigin(status: focusStatus, value: focusedValue)
        let resolvedHit = SelectionHit.resolve(at: hit, previous: previous?.sourceHit) { point in
            var hitElement: AXUIElement?
            let status = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hitElement)
            return SelectionOrigin(status: status, value: hitElement)
        }
        // Bound work on deep AX trees and slow clients. The controller coalesces later input.
        let deadline = ProcessInfo.processInfo.systemUptime + 0.8
        guard let verified = verifiedSources(focus: focus, hit: resolvedHit.origin, hint: hint, pid: pid, deadline: deadline)
        else { return nil }
        // A focused editor may retain its selection when a title bar or
        // another control in the window was dragged.
        if let target = resolvedHit.origin.element, let role = attribute(kAXRoleAttribute, of: target) as? String {
            guard role != kAXWindowRole, role != kAXApplicationRole,
                  NativeSelectionCopy.permitsHit(role, subrole: attribute(kAXSubroleAttribute, of: target) as? String)
            else { return nil }
        }
        let candidates = previous.map { [$0.element] } ?? verified

        var seen: [AXUIElement] = []
        for item in candidates where !seen.contains(where: { CFEqual($0, item) }) {
            guard ProcessInfo.processInfo.systemUptime < deadline, !IsSecureEventInputEnabled() else { return nil }
            seen.append(item)
            let rangeObject = attribute(kAXSelectedTextRangeAttribute, of: item)
            let range = textRange(rangeObject)
            let marker = nonemptyMarker(attribute(kAXSelectedTextMarkerRangeAttribute, of: item))
            if rangeObject != nil && range == nil && marker == nil { continue }
            let text = selectedString(
                direct: { attribute(kAXSelectedTextAttribute, of: item) as? String },
                marked: {
                    marker.flatMap { parameter(kAXStringForTextMarkerRangeParameterizedAttribute, of: item, value: $0) as? String }
                },
                ranged: {
                    guard range != nil, let rangeObject else { return nil }
                    return parameter(kAXStringForRangeParameterizedAttribute, of: item, value: rangeObject) as? String
                }
            )
            guard let text else { continue }
            var bounds: CGRect?
            if range != nil, let rangeObject {
                bounds = rectangle(parameter(kAXBoundsForRangeParameterizedAttribute, of: item, value: rangeObject))
            }
            return SelectionSnapshot(pid: pid, element: item, focus: focus.element, text: text,
                                     range: range, marker: marker, bounds: bounds, sourceHit: resolvedHit.captured)
        }
        return nil
    }

    private static func selectedString(direct: () -> String?, marked: () -> String?, ranged: () -> String?) -> String? {
        if let text = direct(), !text.isEmpty { return text }
        if let text = marked(), !text.isEmpty { return text }
        if let text = ranged(), !text.isEmpty { return text }
        return nil
    }

    private static func verifiedSources(focus: SelectionOrigin, hit: SelectionOrigin, hint: AXUIElement?,
                                        pid: pid_t, deadline: TimeInterval) -> [AXUIElement]? {
        if case .failed = focus { return nil }
        if case .failed = hit { return nil }
        var paths: [[AXUIElement]] = []
        guard let focusPath = path(from: focus.element, pid: pid, deadline: deadline, checked: &paths),
              let hitPath = path(from: hit.element, pid: pid, deadline: deadline, checked: &paths),
              !focusPath.isEmpty || !hitPath.isEmpty,
              let hintPath = path(from: hint, pid: pid, deadline: deadline, checked: &paths) else { return nil }
        return hintPath + hitPath + focusPath
    }

    private static func nonemptyMarker(_ value: CFTypeRef?) -> AXTextMarkerRange? {
        guard let value, CFGetTypeID(value) == AXTextMarkerRangeGetTypeID() else { return nil }
        let range = value as! AXTextMarkerRange
        return CFEqual(AXTextMarkerRangeCopyStartMarker(range), AXTextMarkerRangeCopyEndMarker(range)) ? nil : range
    }

    // Validate the containing controls before asking for any selected text.
    // A failed AX request to an unresponsive app stops this path.
    private static func path(from first: AXUIElement?, pid: pid_t, deadline: TimeInterval,
                             checked: inout [[AXUIElement]]) -> [AXUIElement]? {
        var items: [AXUIElement] = []
        var current = first
        while let item = current {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            // Focus, hit and notification often point into the very same WebKit tree.
            // Reuse only ancestors already verified in this individual AX read.
            for path in checked {
                if let i = path.firstIndex(where: { CFEqual($0, item) }) {
                    let result = items + path[i...]
                    checked.append(result)
                    return result
                }
            }
            var owner: pid_t = 0
            guard AXUIElementGetPid(item, &owner) == .success, owner == pid else { return nil }
            AXUIElementSetMessagingTimeout(item, 0.15)
            guard let role = attribute(kAXRoleAttribute, of: item) as? String else { return nil }
            let readable = allowsReading(role: role) { name in
                var value: CFTypeRef?
                let status = AXUIElementCopyAttributeValue(item, name as CFString, &value)
                return (status, value)
            }
            guard readable else { return nil }
            if role == kAXApplicationRole || role == kAXWindowRole {
                checked.append(items)
                return items
            }
            guard items.count < 32, !items.contains(where: { CFEqual($0, item) }) else { return nil }
            items.append(item)
            var parent: CFTypeRef?
            let next = AXUIElementCopyAttributeValue(item, kAXParentAttribute as CFString, &parent)
            // Every non-root AX element must identify its parent. A detached
            // control cannot establish that its enclosing window permits access.
            guard next == .success, let nextItem = element(parent) else { return nil }
            current = nextItem
        }
        return items
    }

    private static func allowsReading(role: String, query: (String) -> (AXError, CFTypeRef?)) -> Bool {
        guard role != kAXSecureTextFieldSubrole else { return false }
        let protected = NSAccessibility.Attribute.containsProtectedContent.rawValue
        for name in [kAXSubroleAttribute, protected] {
            let (status, value) = query(name)
            if status == .attributeUnsupported || status == .noValue { continue }
            guard status == .success else { return false }
            if name == kAXSubroleAttribute {
                guard let subrole = value as? String, subrole != kAXSecureTextFieldSubrole else { return false }
            } else {
                guard let flag = value as? Bool, !flag else { return false }
            }
        }
        return true
    }

    private static func attribute(_ name: String, of item: AXUIElement) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func parameter(_ name: String, of item: AXUIElement, value: CFTypeRef) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(item, name as CFString, value, &result) == .success
        else { return nil }
        return result
    }

    private static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func textRange(_ value: CFTypeRef?) -> CFRange? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range),
              range.location >= 0, range.length > 0 else { return nil }
        return range
    }

    private static func rectangle(_ value: CFTypeRef?) -> CGRect? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &rect),
              !rect.isInfinite, !rect.isNull, !rect.isEmpty else { return nil }
        return rect
    }
}

private final class SelectionButton: NSButton {
    var onPress: ((Bool) -> Void)?
    private(set) var trackingPress = false
    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        trackingPress = true
        onPress?(true)
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.15).cgColor
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let press = CABasicAnimation(keyPath: "transform.scale")
            press.fromValue = 1.0
            press.toValue = 0.94
            press.duration = 0.08
            press.fillMode = .forwards
            press.isRemovedOnCompletion = false
            layer?.add(press, forKey: "press")
        }
        defer {
            trackingPress = false
            onPress?(false)
            layer?.removeAnimation(forKey: "press")
            layer?.backgroundColor = nil
        }
        super.mouseDown(with: event)
    }
}

private final class SelectionPanel: NSPanel {
    var onPress: ((Bool, Int) -> Void)?
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private let toolbarWidth: CGFloat
    private var buttons: [SelectionButton] = []
    private var ruleButton: NSButton?
    private var ruleBundle: String?
    private var appName = ""
    private let feedback = NSStackView()
    private let feedbackLabel = NSTextField(labelWithString: "")
    private let feedbackIcon = NSImageView()
    var isTrackingPress: Bool { buttons.contains(where: { $0.trackingPress }) }

    init(target: AnyObject, action: Selector, style: SelectionStyle = SelectionStyle()) {
        let widths: [CGFloat] = style.actions.map { item in
            if style.compact { return 36 }
            return CGFloat((style.verification ? "验证复制" : item.title).count * 14 + 38)
        }
        let offersRules = !style.verification && target is SelectionCopyController
        toolbarWidth = widths.reduce(8, +) + (offersRules ? 28 : 0)
        let size = NSSize(width: toolbarWidth, height: 36)
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let rect = NSRect(origin: .zero, size: size)
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let controls: NSView
        if opaque {
            let box = NSBox(frame: rect)
            box.boxType = .custom
            box.borderWidth = 0
            box.fillColor = .windowBackgroundColor
            box.cornerRadius = 13
            controls = box
        } else {
            let material = NSVisualEffectView(frame: rect)
            material.material = .popover
            material.state = .active
            material.wantsLayer = true
            material.layer?.cornerRadius = 13
            material.layer?.masksToBounds = true
            controls = material
        }
        contentView = controls

        var left: CGFloat = 4
        for (item, width) in zip(style.actions, widths) {
            let title = style.verification ? "验证复制" : item.title
            let button = SelectionButton(title: style.compact ? "" : title, target: target, action: action)
            button.onPress = { [weak self] tracking in self?.onPress?(tracking, item.rawValue) }
            button.wantsLayer = true
            button.layer?.cornerRadius = 7
            button.setButtonType(.momentaryChange)
            if #available(macOS 26.0, *), !opaque {
                button.bezelStyle = .glass
                button.isBordered = true
            } else { button.isBordered = false }
            button.tag = item.rawValue
            button.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)
            button.imagePosition = style.compact ? .imageOnly : .imageLeading
            button.imageHugsTitle = true
            button.toolTip = style.verification ? "复制到验证专用剪贴板" : item.title
            button.setAccessibilityLabel(button.toolTip)
            button.font = .systemFont(ofSize: 13, weight: .medium)
            button.refusesFirstResponder = true
            button.frame = NSRect(x: left, y: 0, width: width, height: size.height)
            controls.addSubview(button)
            buttons.append(button)
            left += width
        }
        if offersRules {
            let more = NSButton(image: NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "按应用控制")!,
                                target: self, action: #selector(showRules(_:)))
            more.frame = NSRect(x: left, y: 3, width: 28, height: 30)
            more.isBordered = false
            more.refusesFirstResponder = true
            controls.addSubview(more)
            ruleButton = more
        }
        feedback.orientation = .horizontal
        feedback.spacing = 6
        feedback.alignment = .centerY
        feedback.translatesAutoresizingMaskIntoConstraints = false
        feedbackLabel.font = .systemFont(ofSize: 13, weight: .medium)
        feedbackIcon.imageScaling = .scaleProportionallyDown
        feedback.addArrangedSubview(feedbackIcon)
        feedback.addArrangedSubview(feedbackLabel)
        controls.addSubview(feedback)
        NSLayoutConstraint.activate([
            feedback.centerXAnchor.constraint(equalTo: controls.centerXAnchor),
            feedback.centerYAnchor.constraint(equalTo: controls.centerYAnchor),
            feedbackIcon.widthAnchor.constraint(equalToConstant: 16),
            feedbackIcon.heightAnchor.constraint(equalToConstant: 16)
        ])
        feedback.isHidden = true
    }

    func configureRules(bundle: String, name: String) {
        ruleBundle = bundle
        appName = name
        ruleButton?.toolTip = "调整 " + name + " 的划词显示"
    }

    @objc private func showRules(_ button: NSButton) {
        guard let ruleBundle else { return }
        let menu = NSMenu()
        let pause = menu.addItem(withTitle: "在 " + appName + " 暂停 1 小时", action: #selector(pauseHere), keyEquivalent: "")
        pause.target = self
        let option = menu.addItem(withTitle: "在此应用仅按住 ⌥ 时显示", action: #selector(toggleOption), keyEquivalent: "")
        option.target = self
        option.state = SelectionRules.shared.optionApps.contains(ruleBundle) ? .on : .off
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: button)
    }

    @objc private func pauseHere() {
        if let ruleBundle { SelectionRules.shared.pause(ruleBundle) }
    }

    @objc private func toggleOption() {
        guard let ruleBundle else { return }
        let rules = SelectionRules.shared
        rules.update(ruleBundle, option: !rules.optionApps.contains(ruleBundle))
    }

    func showFeedback(for result: SelectionResult) {
        showFeedback(result.message, symbol: result.success ? "checkmark" : "exclamationmark.circle",
                     color: result.success ? .systemGreen : .systemOrange)
    }

    func showFeedback(_ message: String, symbol: String, color: NSColor) {
        ruleButton?.isHidden = true
        buttons.forEach { $0.isHidden = true }
        feedbackLabel.stringValue = message
        feedbackIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        feedbackIcon.contentTintColor = color
        feedback.isHidden = false
        let width = max(84, feedbackLabel.intrinsicContentSize.width + 46)
        var origin = CGPoint(x: frame.midX - width / 2, y: frame.minY)
        if let visible = screen?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - width - 4)
        }
        setFrame(NSRect(origin: origin, size: NSSize(width: width, height: frame.height)), display: true)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            feedback.wantsLayer = true
            let appear = CABasicAnimation(keyPath: "opacity")
            appear.fromValue = 0.45
            appear.toValue = 1.0
            appear.duration = 0.12
            feedback.layer?.add(appear, forKey: "receipt")
        }
    }

    func present(near point: NSPoint, within screen: NSRect) {
        feedback.isHidden = true
        ruleButton?.isHidden = ruleBundle == nil
        buttons.forEach { $0.isHidden = false }
        setContentSize(NSSize(width: toolbarWidth, height: 36))
        let size = frame.size
        let x = max(screen.minX + 4, min(point.x - size.width / 2, screen.maxX - size.width - 4))
        let upper = point.y + 12
        let y = upper + size.height < screen.maxY ? upper : point.y - size.height - 12
        setFrameOrigin(CGPoint(x: x, y: max(screen.minY + 4, y)))
        orderFrontRegardless()
    }
}
