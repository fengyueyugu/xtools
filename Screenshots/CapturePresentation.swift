import AppKit
import SwiftUI

@MainActor final class CapturePresentation: NSObject, NSWindowDelegate {
    private struct Pin {
        let window: NSPanel
        var result: CaptureResult
    }
    private struct BackgroundReturn {
        let application: NSRunningApplication?
        let keyWindow: NSWindow?
        let restoreCard: Bool
    }

    private let copy: (CaptureResult) throws -> Void
    private let copyCard: (CaptureResult) async throws -> Void
    private let save: (CaptureResult) async throws -> Void
    private let reveal: (CaptureResult) throws -> Void
    private let background: (CaptureResult) -> Void
    private let edit: (CaptureResult, NSScreen?) -> Void
    private let recognizeText: ((CaptureResult) -> Void)?
    private let stageToShelf: ((CaptureResult) async throws -> Void)?
    private let isOnShelf: ((CaptureResult) -> Bool)?
    private var closingPins = Set<UUID>()
    private let pinnedChanged: (Int) -> Void
    private let reportError: (String) -> Void
    private var card: NSPanel?
    private var cardResult: CaptureResult?
    private var pins: [Pin] = []
    private var activeDrags: [ObjectIdentifier: CaptureDragView] = [:]
    private var backgroundWindow: CaptureBackgroundPanel?
    private var backgroundSource: CaptureBackgroundSource?
    private var backgroundReturn: BackgroundReturn?
    private var returningFromBackground = false
    private var suspended = false
    private var hovering = false
    private var remaining: TimeInterval = 8
    private var timerStarted: TimeInterval?
    private var cardAction: Task<Void, Never>?
    private var actionID: UUID?
    private var timer: Task<Void, Never>?
    var ownsBackgroundFocus: Bool { backgroundWindow != nil || returningFromBackground }

    init(copy: @escaping (CaptureResult) throws -> Void, copyCard: @escaping (CaptureResult) async throws -> Void,
         save: @escaping (CaptureResult) async throws -> Void,
         reveal: @escaping (CaptureResult) throws -> Void, background: @escaping (CaptureResult) -> Void,
         pinnedChanged: @escaping (Int) -> Void, reportError: @escaping (String) -> Void,
         edit: @escaping (CaptureResult, NSScreen?) -> Void = { _, _ in },
         recognizeText: ((CaptureResult) -> Void)? = nil,
         isOnShelf: ((CaptureResult) -> Bool)? = nil,
         stageToShelf: ((CaptureResult) async throws -> Void)? = nil) {
        self.copy = copy
        self.copyCard = copyCard
        self.save = save
        self.reveal = reveal
        self.background = background
        self.edit = edit
        self.recognizeText = recognizeText
        self.stageToShelf = stageToShelf
        self.isOnShelf = isOnShelf
        self.pinnedChanged = pinnedChanged
        self.reportError = reportError
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func suspendForCapture() {
        cardAction?.cancel()
        suspended = true
        hovering = false
        pauseTimer()
        (card?.contentView as? CaptureCardView)?.dragView.cancelPreparation()
        card?.orderOut(nil)
        pins.forEach { $0.window.orderOut(nil) }
        backgroundWindow?.orderOut(nil)
    }

    func resumeAfterCapture(showing result: CaptureResult?, replaced: Bool, updatedPin: CaptureResult? = nil) {
        suspended = false
        pins.forEach { $0.window.orderFrontRegardless() }
        backgroundWindow?.orderFrontRegardless()
        if let result { showCard(for: result) }
        else if let updatedPin, cardResult?.id == updatedPin.id { showCard(for: updatedPin) }
        else if replaced { dismissCard() }
        else if backgroundWindow == nil {
            card?.orderFrontRegardless()
            hovering = card?.frame.contains(NSEvent.mouseLocation) == true
            scheduleTimer()
        }
    }

    func dismissCard() {
        cardAction?.cancel()
        cardAction = nil
        actionID = nil
        pauseTimer()
        (card?.contentView as? CaptureCardView)?.dragView.cancelPreparation()
        card?.close()
        card = nil
        cardResult = nil
        hovering = false
    }

    func updateCard(for result: CaptureResult) {
        if cardResult?.id == result.id { showCard(for: result) }
    }

    func showCard(for result: CaptureResult) {
        dismissCard()
        guard !suspended, let display = screen(for: result) else { return }
        do {
            let thumb = try CaptureRaster.preview(result.image, maxSide: 216)
            let cardView = CaptureCardView(result: result, thumb: thumb)
            cardView.hoverChanged = { [weak self] hovering in
                self?.hovering = hovering
                if hovering { self?.pauseTimer() }
                else { self?.scheduleTimer() }
            }
            cardView.dragView.onBegin = { [weak self] source in
                self?.activeDrags[ObjectIdentifier(source)] = source
                self?.pauseTimer()
            }
            cardView.dragView.onEnd = { [weak self] source in
                self?.activeDrags.removeValue(forKey: ObjectIdentifier(source))
                self?.scheduleTimer()
            }
            cardView.dragView.onError = { [weak self, weak cardView] message in
                cardView?.show(message)
                self?.reportError(message)
            }
            let feedback: (Error) -> Void = { [weak self, weak cardView] error in
                cardView?.show(error.localizedDescription)
                self?.reportError(error.localizedDescription)
            }
            cardView.copy = { [weak self, weak cardView] in
                guard let self, let cardView else { return }
                self.perform(result, view: cardView, progress: "正在复制…") {
                    try await self.copyCard(result)
                    return "已复制截图"
                }
            }
            cardView.save = { [weak self, weak cardView] in
                guard let self, let cardView else { return }
                if cardView.offersFinder {
                    do { try self.reveal(result) }
                    catch { cardView.offerSaveInstead(); feedback(error) }
                } else {
                    self.perform(result, view: cardView, progress: "正在保存…") {
                        try await self.save(result)
                        return "已保存"
                    }
                }
            }
            cardView.pin = { [weak self, weak cardView] in
                guard let self, let cardView else { return }
                if max(result.image.width, result.image.height) <= 480 {
                    do { try self.pin(result); cardView.show("已钉图") }
                    catch { feedback(error) }
                    return
                }
                self.perform(result, view: cardView, progress: "正在准备钉图…") {
                    let prepared = try await result.preparingTransfer()
                    let image = try await CaptureWorker.shared.run { try CaptureRaster.preview(result.image, maxSide: 1920) }
                    try Task.checkCancellation()
                    try self.pin(prepared, preview: image)
                    return "已钉图"
                }
            }
            cardView.background = { [weak self] in self?.background(result) }
            cardView.recognizeText = { [weak self] in self?.recognizeText?(result) }
            cardView.stageToShelf = { [weak self, weak cardView] in
                guard let self, let cardView, let stage = self.stageToShelf else { return }
                self.perform(result, view: cardView, progress: "正在放入暂存架…") {
                    try await stage(result)
                    return "已放到暂存架"
                }
            }
            cardView.dismiss = { [weak self] in self?.dismissCard() }
            let window = CapturePassivePanel(contentRect: cardView.bounds, styleMask: [.borderless, .nonactivatingPanel],
                                             backing: .buffered, defer: false, screen: display)
            window.contentView = cardView
            window.title = "截图结果"
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            configure(window)
            let visible = display.visibleFrame
            window.setFrameOrigin(CGPoint(x: visible.maxX - cardView.bounds.width - 16, y: visible.minY + 16))
            card = window
            cardResult = result
            remaining = 8
            if !ownsBackgroundFocus {
                window.orderFrontRegardless()
                hovering = window.frame.contains(NSEvent.mouseLocation)
            }
            scheduleTimer()
        } catch { reportError(error.localizedDescription) }
    }

    private func perform(_ result: CaptureResult, view: CaptureCardView, progress: String,
                         operation: @escaping @MainActor () async throws -> String) {
        guard cardAction == nil, cardResult?.revision == result.revision else { return }
        let token = UUID()
        actionID = token
        pauseTimer()
        view.show(progress)
        cardAction = Task { [weak self, weak view] in
            guard let self else { return }
            defer {
                if self.actionID == token {
                    self.cardAction = nil
                    self.actionID = nil
                    self.scheduleTimer()
                }
            }
            do {
                try Task.checkCancellation()
                let message = try await operation()
                if self.actionID == token { view?.show(message) }
            } catch {
                guard !Task.isCancelled, self.actionID == token else { return }
                view?.show(error.localizedDescription)
                self.reportError(error.localizedDescription)
            }
        }
    }

    private func configure(_ window: NSPanel) {
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.becomesKeyOnlyIfNeeded = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    private func screen(for result: CaptureResult) -> NSScreen? {
        NSScreen.screens.first { CaptureDisplay.id(of: $0) == result.displayID } ?? NSScreen.main
    }

    private func pauseTimer() {
        if let timerStarted {
            remaining = max(0, remaining - (ProcessInfo.processInfo.systemUptime - timerStarted))
        }
        timerStarted = nil
        timer?.cancel()
        timer = nil
    }

    private func scheduleTimer() {
        guard card != nil, cardAction == nil, timer == nil, !suspended, !ownsBackgroundFocus, !hovering, activeDrags.isEmpty else { return }
        timerStarted = ProcessInfo.processInfo.systemUptime
        let seconds = remaining
        timer = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(seconds))
                self?.dismissCard()
            } catch {}
        }
    }

    func pin(_ result: CaptureResult, preview: CGImage? = nil) throws {
        if let pin = pins.first(where: { $0.result.id == result.id }) {
            pin.window.orderFrontRegardless()
            return
        }
        guard pins.count < 3 else { throw PinError.limit }
        try checkPinBudget(result)
        guard let display = screen(for: result) else { throw AreaCaptureError.displayChanged }
        let image = try preview ?? CaptureRaster.preview(result.image, maxSide: 1920)
        let visible = display.visibleFrame
        let width = Double(image.width), height = Double(image.height)
        let scale = min(1, 460 / width, 350 / height, 0.7 * visible.width / width, 0.7 * visible.height / height)
        let bounds = CapturePinView.frameSize(for: CGSize(width: width * scale, height: height * scale))
        let frame = CGRect(origin: .zero, size: bounds)
        let window = CapturePassivePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                         backing: .buffered, defer: false, screen: display)
        configure(window)
        window.title = "截图参考"
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.acceptsMouseMovedEvents = true
        window.delegate = self
        let id = result.id
        let view = CapturePinView(frame: frame, image: image, edit: { [weak self] in
            guard let self, let pin = self.pins.first(where: { $0.result.id == id }) else { return }
            self.edit(pin.result, pin.window.screen)
        }) { [weak self] in
            guard let self, let pin = self.pins.first(where: { $0.result.id == id }) else { return false }
            do {
                try self.copy(pin.result)
                return true
            } catch {
                self.reportError(error.localizedDescription)
                return false
            }
        }
        view.requestClose = { [weak self] in self?.requestClose(id: id) }
        window.contentView = view
        let offset = CGFloat(pins.count) * 26
        window.setFrameTopLeftPoint(CGPoint(x: visible.maxX - window.frame.width - 20 - offset, y: visible.maxY - 26 - offset))
        window.constrainFrameToVisible(visible)
        pins.append(Pin(window: window, result: result))
        pinnedChanged(pins.count)
        if !suspended { window.orderFrontRegardless() }
    }

    private func checkPinBudget(_ result: CaptureResult) throws {
        let others = pins.filter { $0.result.id != result.id }
        let pixels = others.reduce(result.image.width * result.image.height) {
            $0 + $1.result.image.width * $1.result.image.height
        }
        guard pixels <= 36_000_000 else { throw PinError.size }
    }

    func updatePin(_ result: CaptureResult) async throws {
        let image = try await CaptureWorker.shared.run { try CaptureRaster.preview(result.image, maxSide: 1920) }
        try Task.checkCancellation()
        guard let index = pins.firstIndex(where: { $0.result.id == result.id }),
              let view = pins[index].window.contentView as? CapturePinView else { throw PinError.closed }
        try checkPinBudget(result)
        pins[index].result = result
        view.updateImage(image)
        if backgroundSource?.id == result.id { backgroundSource?.image = result.image }
    }

    private func requestClose(id: UUID) {
        guard let pin = pins.first(where: { $0.result.id == id }), !closingPins.contains(id) else { return }
        guard let stageToShelf, isOnShelf?(pin.result) != true else { pin.window.close(); return }
        closingPins.insert(id)
        defer { closingPins.remove(id) }
        let alert = NSAlert()
        alert.messageText = "关闭前放入暂存架？"
        alert.informativeText = "这张图和当前标注会保存在本机，退出 XTools 后仍可从暂存架取用。"
        alert.addButton(withTitle: "放入暂存架")
        alert.addButton(withTitle: "直接关闭")
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        alert.window.level = .floating
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            Task { [weak self] in
                guard let self, self.closingPins.insert(id).inserted else { return }
                defer { self.closingPins.remove(id) }
                do {
                    try await stageToShelf(pin.result)
                    if self.pins.contains(where: { $0.result.revision == pin.result.revision }) { pin.window.close() }
                } catch {
                    self.reportError(error.localizedDescription)
                    let failure = NSAlert()
                    failure.messageText = "暂存失败，已保留钉图"
                    failure.informativeText = error.localizedDescription
                    failure.runModal()
                }
            }
        case .alertSecondButtonReturn: pin.window.close()
        default: break
        }
    }

    func closePins(asking: Bool = false) {
        for pin in pins {
            if asking { requestClose(id: pin.result.id) }
            else { pin.window.close() }
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow {
            if window === backgroundWindow { finishBackground() }
            else if let index = pins.firstIndex(where: { $0.window === window }) {
                pins.remove(at: index)
                pinnedChanged(pins.count)
            }
        }
    }

    private func finishBackground() {
        let previous = backgroundReturn
        backgroundWindow = nil
        backgroundSource = nil
        backgroundReturn = nil
        returningFromBackground = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            defer {
                self.returningFromBackground = false
                self.scheduleTimer()
            }
            guard self.backgroundWindow == nil else { return }
            if NSApp.isActive, let application = previous?.application {
                if application.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                    if previous?.keyWindow?.isVisible == true { previous?.keyWindow?.makeKeyAndOrderFront(nil) }
                } else { application.activate() }
            }
            if previous?.restoreCard == true, !self.suspended {
                self.card?.orderFrontRegardless()
                self.hovering = self.card?.frame.contains(NSEvent.mouseLocation) == true
            }
        }
    }

    @objc private func screensChanged() {
        for pin in pins {
            let window = pin.window
            guard let visible = (window.screen ?? screen(for: pin.result))?.visibleFrame else { continue }
            window.constrainFrameToVisible(visible)
        }
        if let card, let cardResult, let visible = screen(for: cardResult)?.visibleFrame {
            card.setFrameOrigin(CGPoint(x: visible.maxX - card.frame.width - 16, y: visible.minY + 16))
        }
    }

    func showBackground(of result: CaptureResult, deliver: @escaping (CGImage, CaptureDestination) async throws -> Void) {
        if let backgroundWindow {
            backgroundWindow.makeKeyAndOrderFront(nil)
            return
        }
        backgroundReturn = BackgroundReturn(application: NSWorkspace.shared.frontmostApplication,
                                            keyWindow: NSApp.isActive ? NSApp.keyWindow : nil,
                                            restoreCard: card?.isVisible == true)
        pauseTimer()
        hovering = false
        card?.orderOut(nil)
        let source = CaptureBackgroundSource(result: result)
        let view = CaptureBackgroundView(source: source, deliver: deliver)
        let window = CaptureBackgroundPanel(contentRect: CGRect(x: 0, y: 0, width: 675, height: 510),
                                            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                                            backing: .buffered, defer: false, screen: screen(for: result))
        configure(window)
        window.becomesKeyOnlyIfNeeded = false
        window.title = "截图背景"
        window.contentMinSize = CGSize(width: 420, height: 405)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.delegate = self
        backgroundWindow = window
        backgroundSource = source
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    private enum PinError: LocalizedError {
        case limit, size, closed
        var errorDescription: String? {
            switch self {
            case .limit: return "最多钉住三张截图，请先关闭一张。"
            case .size: return "参考图占用过大，请先关闭一张或缩小截图。"
            case .closed: return "这张钉图已经关闭。"
            }
        }
    }
}

@MainActor private final class CaptureBackgroundPanel: NSPanel {
    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}

@MainActor private final class CapturePassivePanel: NSPanel {
    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { false }
}

@MainActor private final class CaptureCardView: NSView {
    let dragView: CaptureDragView
    var hoverChanged: ((Bool) -> Void)?
    var copy: (() -> Void)?
    var save: (() -> Void)?
    var pin: (() -> Void)?
    var background: (() -> Void)?
    var recognizeText: (() -> Void)?
    var stageToShelf: (() -> Void)?
    var dismiss: (() -> Void)?
    private(set) var offersFinder: Bool
    private let detail = NSTextField(labelWithString: "")
    private var fileButton: NSButton?
    private var area: NSTrackingArea?

    init(result: CaptureResult, thumb: CGImage) {
        dragView = CaptureDragView(result: result, thumb: thumb)
        offersFinder = result.availableFile != nil
        super.init(frame: CGRect(x: 0, y: 0, width: 416, height: 125))
        let material: NSView
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            let opaque = NSBox(frame: bounds)
            opaque.boxType = .custom
            opaque.borderWidth = 0
            opaque.fillColor = .windowBackgroundColor
            opaque.cornerRadius = 15
            material = opaque
        } else if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: bounds)
            glass.cornerRadius = 15
            glass.tintColor = NSColor.windowBackgroundColor.withAlphaComponent(0.32)
            material = glass
        } else {
            let effect = NSVisualEffectView(frame: bounds)
            effect.material = .popover
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = 15
            effect.layer?.masksToBounds = true
            material = effect
        }
        addSubview(material)
        let content = NSView(frame: bounds)
        if #available(macOS 26, *), let glass = material as? NSGlassEffectView {
            glass.contentView = content
        } else { material.addSubview(content) }
        dragView.frame = CGRect(x: 11, y: 48, width: 85, height: 64)
        content.addSubview(dragView)
        let delivery = result.file != nil ? "已保存" : result.isEdited ? "已编辑" : result.isStagedOnly ? "截图成品" : "已复制"
        let title = NSTextField(labelWithString: result.mode.rawValue + " · " + delivery)
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.frame = CGRect(x: 106, y: 87, width: 163, height: 21)
        content.addSubview(title)
        detail.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        detail.textColor = NSColor.labelColor.withAlphaComponent(0.76)
        detail.lineBreakMode = .byTruncatingTail
        detail.frame = CGRect(x: 106, y: 57, width: 198, height: 22)
        detail.stringValue = "\(result.image.width) × \(result.image.height) · 拖动缩略图"
        content.addSubview(detail)
        let actions: [(String, Selector, CGFloat)] = [
            ("复制", #selector(copyClick), 56), (offersFinder ? "Finder" : "保存", #selector(saveClick), 60),
            ("背景…", #selector(backgroundClick), 66),
            ("钉图", #selector(pinClick), 53), ("取字", #selector(recognizeTextClick), 53),
            ("暂存架", #selector(stageToShelfClick), 64)
        ]
        var left: CGFloat = 12
        for (label, selector, width) in actions {
            let button = NSButton(title: label, target: self, action: selector)
            button.bezelStyle = .rounded
            if selector == #selector(backgroundClick) {
                button.image = CaptureGlyph.background.image()
                button.imagePosition = .imageLeading
            }
            button.frame = CGRect(x: left, y: 11, width: width, height: 29)
            content.addSubview(button)
            if selector == #selector(saveClick) { fileButton = button }
            left += width + 6
        }
        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "关闭截图结果")!,
                             target: self, action: #selector(dismissClick))
        close.bezelStyle = .accessoryBarAction
        close.frame = CGRect(x: 380, y: 85, width: 23, height: 24)
        content.addSubview(close)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ message: String) { detail.stringValue = message; detail.toolTip = message }

    func offerSaveInstead() {
        offersFinder = false
        fileButton?.title = "保存"
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        area = tracking
        addTrackingArea(tracking)
    }

    override func mouseEntered(with event: NSEvent) { hoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { hoverChanged?(false) }
    @objc private func copyClick() { copy?() }
    @objc private func saveClick() { save?() }
    @objc private func pinClick() { pin?() }
    @objc private func backgroundClick() { background?() }
    @objc private func recognizeTextClick() { recognizeText?() }
    @objc private func stageToShelfClick() { stageToShelf?() }
    @objc private func dismissClick() { dismiss?() }
}

@MainActor private final class CaptureDragView: NSImageView, NSDraggingSource {
    private let result: CaptureResult
    private var start: CGPoint?
    private var file: CaptureDragFile?
    var onBegin: ((CaptureDragView) -> Void)?
    var onEnd: ((CaptureDragView) -> Void)?
    var onError: ((String) -> Void)?

    init(result: CaptureResult, thumb: CGImage) {
        self.result = result
        super.init(frame: .zero)
        image = NSImage(cgImage: thumb, size: .zero)
        imageScaling = .scaleProportionallyUpOrDown
        toolTip = "拖动截图到 Finder 或已打开的应用"
        setAccessibilityLabel("可拖动的截图")
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var preparation: Task<Void, Never>?
    private var prepared: CaptureDragFile?
    private var pendingEvent: NSEvent?

    override func mouseDown(with event: NSEvent) {
        cancelPreparation()
        start = event.locationInWindow
        preparation = Task { [weak self, result] in
            do {
                let payload = try await CaptureWorker.shared.run { try CaptureDragFile(result: result) }
                guard let self, !Task.isCancelled, self.start != nil, self.window?.isVisible == true else {
                    payload.finish(accepted: false)
                    return
                }
                self.prepared = payload
                self.startWhenReady()
            } catch { if !Task.isCancelled { self?.onError?(error.localizedDescription) } }
        }
    }

    override func mouseUp(with event: NSEvent) { cancelPreparation() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { cancelPreparation() }
    }

    func cancelPreparation() {
        preparation?.cancel()
        preparation = nil
        prepared?.finish(accepted: false)
        prepared = nil
        pendingEvent = nil
        start = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, file == nil, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 4 else { return }
        pendingEvent = event
        startWhenReady()
    }

    private func startWhenReady() {
        guard let event = pendingEvent, let payload = prepared, window?.isVisible == true else { return }
        file = payload
        prepared = nil
        pendingEvent = nil
        start = nil
        let item = NSDraggingItem(pasteboardWriter: payload.url as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        onBegin?(self)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        file?.finish(accepted: !operation.isEmpty)
        file = nil
        onEnd?(self)
    }
}

private extension NSWindow {
    func constrainFrameToVisible(_ visible: CGRect) {
        var adjusted = frame
        if adjusted.width > visible.width || adjusted.height > visible.height {
            let scale = min(visible.width / adjusted.width, visible.height / adjusted.height)
            adjusted.size = CGSize(width: adjusted.width * scale, height: adjusted.height * scale)
        }
        adjusted.origin.x = min(max(visible.minX, adjusted.minX), visible.maxX - adjusted.width)
        adjusted.origin.y = min(max(visible.minY, adjusted.minY), visible.maxY - adjusted.height)
        setFrame(adjusted, display: true)
    }
}
