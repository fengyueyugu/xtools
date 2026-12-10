import AppKit

enum CaptureDestination { case clipboard, file }

@MainActor private final class CaptureScreenPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor final class AreaCaptureEditor: NSObject {
    enum Phase { case selecting, fetching, editing }
    private(set) var phase = Phase.selecting
    private(set) var selection = CGRect.zero
    private(set) var image: CGImage?
    private(set) var marks: [CaptureMark] = []
    private(set) var draft: CaptureMark?
    private(set) var tool: MarkupTool = .arrow
    private(set) var message: String?
    private var undone: [CaptureMark] = []
    private var anchor: CGPoint?
    private var panels: [CaptureScreenPanel] = []
    private var toolbar: NSView?
    private var toolButtons: [MarkupTool: NSButton] = [:]
    private var undoButton: NSButton?
    private var redoButton: NSButton?
    private var textField: NSTextField?
    private var textPoint: CGPoint?
    private var snapshotTask: Task<Void, Never>?
    private var observations: [(NotificationCenter, NSObjectProtocol)] = []
    private var completion: CheckedContinuation<Void, Error>?
    private let surfaces: () -> [(NSScreen, CGRect)]
    private let snapshot: (CGRect) async throws -> CGImage
    private let deliver: (CGImage, CGSize, CaptureDestination) throws -> Void
    private let initialSelection: CGRect?
    private let choosesScrollRegion: Bool
    var editingText: Bool { textField != nil }
    var canAdjustSelection: Bool { phase != .selecting && marks.isEmpty && undone.isEmpty && draft == nil && !editingText }

    init(surfaces: @escaping () -> [(NSScreen, CGRect)] = { NSScreen.screens.map { ($0, $0.frame) } },
         initialSelection: CGRect? = nil,
         initialMessage: String? = nil,
         choosesScrollRegion: Bool = false,
         snapshot: @escaping (CGRect) async throws -> CGImage = {
        try await CaptureRaster.capture($0, excludingApp: ProcessInfo.processInfo.processIdentifier)
    }, deliver: @escaping (CGImage, CGSize, CaptureDestination) throws -> Void) {
        self.surfaces = surfaces
        self.snapshot = snapshot
        self.deliver = deliver
        self.initialSelection = initialSelection
        self.choosesScrollRegion = choosesScrollRegion
        self.message = initialMessage
    }

    func run() async throws {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { continuation in
            self.completion = continuation
            let initial = NSEvent.mouseLocation
            for (screen, frame) in surfaces() {
                let panel = CaptureScreenPanel(contentRect: frame, styleMask: [.borderless],
                                               backing: .buffered, defer: false, screen: screen)
                panel.setFrame(frame, display: false)
                panel.level = .screenSaver
                panel.hasShadow = false
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.hidesOnDeactivate = false
                panel.isReleasedWhenClosed = false
                panel.isMovable = false
                panel.animationBehavior = .none
                panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
                let canvas = RegionCanvas(editor: self, screenFrame: frame)
                panel.contentView = canvas
                panels.append(panel)
            }
            guard !panels.isEmpty else { finish(.failure(AreaCaptureError.displayChanged)); return }
            watch(.default, NSApplication.didChangeScreenParametersNotification) { [weak self] in
                self?.finish(.failure(AreaCaptureError.displayChanged))
            }
            watch(NSWorkspace.shared.notificationCenter, NSWorkspace.willSleepNotification) { [weak self] in self?.cancel() }
            watch(.default, NSApplication.didResignActiveNotification) { [weak self] in self?.cancel() }
            NSApp.activate()
            for panel in panels { panel.orderFrontRegardless() }
            let focusPoint = initialSelection.map { CGPoint(x: $0.midX, y: $0.midY) } ?? initial
            let focus = panels.first { $0.frame.contains(focusPoint) } ?? panels[0]
            focus.makeKeyAndOrderFront(nil)
            focus.makeFirstResponder(focus.contentView)
            if let initialSelection {
                selection = initialSelection
                fetch(near: focusPoint)
            }
        }
    }

    private func watch(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in action() }
        observations.append((center, token))
    }

    func cancel() { finish(.failure(CancellationError())) }

    private func finish(_ result: Result<Void, Error>) {
        guard let completion else { return }
        self.completion = nil
        snapshotTask?.cancel()
        snapshotTask = nil
        for (center, token) in observations { center.removeObserver(token) }
        observations.removeAll()
        finishText(commit: false)
        clearToolbar()
        for panel in panels { panel.orderOut(nil); panel.contentView = nil; panel.close() }
        panels.removeAll()
        image = nil
        marks.removeAll()
        undone.removeAll()
        completion.resume(with: result)
    }

    private func refresh() {
        panels.forEach { $0.contentView?.needsDisplay = true }
        undoButton?.isEnabled = !marks.isEmpty
        redoButton?.isEnabled = !undone.isEmpty
    }

    func beginDrag(_ p: CGPoint) {
        guard completion != nil, phase != .fetching else { return }
        message = nil
        if phase == .selecting {
            anchor = p
            selection = .zero
        } else if !choosesScrollRegion, selection.contains(p) {
            guard finishText(commit: true) else { return }
            let local = localPoint(p)
            if tool == .text { beginText(at: p); return }
            if tool == .number {
                let number = marks.lazy.filter { $0.tool == .number }.count + 1
                append(CaptureMark(tool: .number, start: local, end: local, caption: String(number)))
                return
            }
            draft = CaptureMark(tool: tool, start: local, end: local)
        }
        refresh()
    }

    func drag(_ p: CGPoint) {
        if phase == .selecting, let anchor {
            selection = CaptureGeometry.rect(between: anchor, and: p).integral
            refresh()
        } else if phase == .editing, var mark = draft {
            let oldBounds = CaptureGeometry.rect(between: mark.start, and: mark.end)
            mark.end = localPoint(p)
            draft = mark
            let newBounds = CaptureGeometry.rect(between: mark.start, and: mark.end)
            // Only repaint the growing/shrinking stroke; the frozen image can be multi-display Retina.
            let region = oldBounds.union(newBounds).insetBy(dx: -20, dy: -20)
                .offsetBy(dx: selection.minX, dy: selection.minY)
            for panel in panels where panel.frame.intersects(region) {
                panel.contentView?.setNeedsDisplay(panel.convertFromScreen(region))
            }
        }
    }

    func endDrag(_ p: CGPoint) {
        if phase == .selecting, anchor != nil {
            drag(p)
            anchor = nil
            guard selection.width >= 3 && selection.height >= 3 else {
                selection = .zero; refresh(); return
            }
            fetch(near: p)
        } else if phase == .editing, draft != nil {
            drag(p)
            let mark = draft
            draft = nil
            if let mark, mark.isVisible { append(mark) }
            else { refresh() }
        }
    }

    private func fetch(near point: CGPoint, debounced: Bool = false) {
        snapshotTask?.cancel()
        phase = .fetching
        image = nil
        clearToolbar()
        refresh()
        let rect = selection
        snapshotTask = Task { [weak self, snapshot] in
            do {
                if debounced { try await Task.sleep(for: .milliseconds(24)) }
                let bitmap = try await snapshot(rect)
                guard let self, !Task.isCancelled, self.completion != nil else { return }
                self.image = bitmap
                self.phase = .editing
                self.attachToolbar(near: point)
                self.refresh()
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.finish(.failure(error))
            }
        }
    }

    func adjust(by delta: CGVector, resizing: Bool) {
        guard canAdjustSelection else { return }
        guard let rect = CaptureGeometry.nudge(selection, by: delta, resizing: resizing, within: panels.map(\.frame)) else { return }
        selection = rect
        fetch(near: CGPoint(x: rect.midX, y: rect.midY), debounced: true)
    }

    private func append(_ mark: CaptureMark) {
        undone.removeAll()
        marks.append(mark)
        refresh()
    }

    private func beginText(at point: CGPoint) {
        guard let panel = panels.first(where: { $0.frame.contains(point) }), let canvas = panel.contentView else { return }
        let landed = panel.convertPoint(fromScreen: point)
        let width = min(238, canvas.bounds.width - 12)
        let height: CGFloat = 26
        let field = NSTextField(frame: CGRect(x: min(landed.x, canvas.bounds.width - width - 6),
                                              y: min(max(6, landed.y - height / 2), canvas.bounds.height - height - 6),
                                              width: width, height: height))
        field.placeholderString = "输入文字，回车确认"
        field.font = .systemFont(ofSize: 14, weight: .medium)
        field.usesSingleLineMode = true
        field.delegate = self
        field.setAccessibilityLabel("截图标注文字")
        canvas.addSubview(field)
        textPoint = localPoint(point)
        textField = field
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    @discardableResult
    private func finishText(commit: Bool) -> Bool {
        guard let field = textField, let point = textPoint else { return true }
        if commit, (field.currentEditor() as? NSTextView)?.hasMarkedText() == true {
            message = "请先确认正在输入的文字。"
            refresh()
            return false
        }
        let value = (field.currentEditor()?.string ?? field.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
        textField = nil
        textPoint = nil
        field.delegate = nil
        field.window?.makeFirstResponder(field.superview)
        field.removeFromSuperview()
        message = nil
        if commit, !value.isEmpty {
            append(CaptureMark(tool: .text, start: point, end: point, caption: String(value.prefix(100))))
        } else { refresh() }
        return true
    }

    private func localPoint(_ p: CGPoint) -> CGPoint {
        let clamped = CaptureGeometry.point(p, inside: selection)
        return CGPoint(x: clamped.x - selection.minX, y: clamped.y - selection.minY)
    }

    func setTool(_ newTool: MarkupTool) {
        guard finishText(commit: true) else { return }
        tool = newTool
        for (kind, button) in toolButtons {
            button.state = kind == tool ? .on : .off
            button.contentTintColor = kind == tool ? .systemMint : .labelColor
            button.setAccessibilityValue(kind == tool ? "已选择" : "未选择")
        }
    }

    @objc private func arrow() { setTool(.arrow) }
    @objc private func rectangle() { setTool(.rectangle) }
    @objc private func cover() { setTool(.cover) }
    @objc private func text() { setTool(.text) }
    @objc private func number() { setTool(.number) }
    @objc func undo() {
        guard let mark = marks.popLast() else { return }
        undone.append(mark)
        message = nil
        refresh()
    }
    @objc func redo() {
        guard let mark = undone.popLast() else { return }
        marks.append(mark)
        message = nil
        refresh()
    }
    @objc private func reselect() {
        guard phase == .editing else { return }
        finishText(commit: false)
        clearToolbar()
        marks.removeAll(); undone.removeAll(); draft = nil; image = nil; selection = .zero; message = nil
        phase = .selecting
        refresh()
    }

    @objc private func cancelButton() { cancel() }
    @objc private func copyButton() { complete(.clipboard) }
    @objc private func saveButton() { complete(.file) }

    func complete(_ destination: CaptureDestination) {
        guard phase == .editing, draft == nil, let image else { return }
        guard finishText(commit: true) else { return }
        do {
            let result = try CaptureRaster.render(image: image, size: selection.size, marks: marks)
            try deliver(result, selection.size, destination)
            finish(.success(()))
        } catch {
            // Retain the frozen region and marks so the user can choose another destination.
            message = destination == .file ? "保存失败，可改用复制。 " + error.localizedDescription : error.localizedDescription
            refresh()
        }
    }

    private func clearToolbar() {
        toolbar?.removeFromSuperview()
        toolbar = nil
        toolButtons.removeAll()
        undoButton = nil
        redoButton = nil
    }

    private func attachToolbar(near point: CGPoint) {
        let panel = panels.first { $0.frame.contains(point) }
            ?? panels.max(by: { a, b in
                let lhs = a.frame.intersection(selection), rhs = b.frame.intersection(selection)
                return lhs.width * lhs.height < rhs.width * rhs.height
            })
        guard let panel, let canvas = panel.contentView else { return }
        let stack = NSStackView()
        stack.orientation = .horizontal; stack.alignment = .centerY; stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 7, bottom: 5, right: 7)
        func control(_ label: String, _ symbol: String, _ selector: Selector, text: String = "") -> NSButton {
            let button = NSButton(title: text, target: self, action: selector)
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.imagePosition = text.isEmpty ? .imageOnly : .imageLeading
            button.bezelStyle = .accessoryBarAction
            button.setButtonType(.momentaryPushIn)
            button.refusesFirstResponder = true
            button.toolTip = label
            button.setAccessibilityLabel(label)
            if text.isEmpty { button.widthAnchor.constraint(equalToConstant: 29).isActive = true }
            stack.addArrangedSubview(button)
            return button
        }
        func divider() {
            let line = NSBox()
            line.boxType = .separator
            line.widthAnchor.constraint(equalToConstant: 1).isActive = true
            line.heightAnchor.constraint(equalToConstant: 18).isActive = true
            stack.addArrangedSubview(line)
        }
        if !choosesScrollRegion {
            toolButtons[.arrow] = control("画箭头 (A)", "arrow.up.right", #selector(arrow))
            toolButtons[.rectangle] = control("画矩形框 (R)", "rectangle", #selector(rectangle))
            toolButtons[.cover] = control("实心遮盖 (B)", "rectangle.fill", #selector(cover))
            toolButtons[.text] = control("文字 (T)", "textformat", #selector(text))
            toolButtons[.number] = control("步骤序号 (N)", "1.circle", #selector(number))
            for button in toolButtons.values { button.setButtonType(.toggle) }
            undoButton = control("撤销上一次标注 (⌘Z)", "arrow.uturn.backward", #selector(undo))
            redoButton = control("重做上一次标注 (⇧⌘Z)", "arrow.uturn.forward", #selector(redo))
            divider()
        }
        _ = control("重新框选", "viewfinder", #selector(reselect))
        _ = control("取消 (Esc)", "xmark", #selector(cancelButton))
        if choosesScrollRegion {
            _ = control("开始长截图 (Return)", "rectangle.portrait.on.rectangle.portrait", #selector(copyButton), text: "开始长截图")
        } else {
            _ = control("保存到设置的目录 (⌘S)", "square.and.arrow.down", #selector(saveButton), text: "保存")
            divider()
            let copy = control("复制到剪贴板 (Return)", "checkmark", #selector(copyButton), text: "复制")
            copy.contentTintColor = .systemMint
        }
        let bar: NSView
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            let solid = NSView()
            solid.wantsLayer = true
            solid.layer?.backgroundColor = NSColor(white: 0.17, alpha: 1).cgColor
            solid.layer?.cornerRadius = 15
            solid.addSubview(stack)
            bar = solid
        } else if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = 15
            glass.contentView = stack
            bar = glass
        } else {
            let fallback = NSVisualEffectView()
            fallback.material = .hudWindow
            fallback.state = .active
            fallback.wantsLayer = true
            fallback.layer?.cornerRadius = 15
            fallback.layer?.masksToBounds = true
            fallback.addSubview(stack)
            bar = fallback
        }
        bar.appearance = NSAppearance(named: .darkAqua)
        bar.setAccessibilityElement(false)
        let size = NSSize(width: max(280, stack.fittingSize.width), height: max(39, stack.fittingSize.height))
        let frame = CaptureGeometry.toolbarFrame(selection: selection, visible: panel.frame.intersection(panel.screen?.visibleFrame ?? panel.frame), size: size)
        bar.frame = panel.convertFromScreen(frame)
        stack.frame = bar.bounds
        stack.autoresizingMask = [.width, .height]
        canvas.addSubview(bar)
        toolbar = bar
        setTool(tool)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            bar.alphaValue = 0
            NSAnimationContext.runAnimationGroup { animation in
                animation.duration = 0.12
                bar.animator().alphaValue = 1
            }
        }
    }
}

extension AreaCaptureEditor: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.insertNewline(_:)): finishText(commit: true)
        case #selector(NSResponder.cancelOperation(_:)): finishText(commit: false)
        default: return false
        }
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field === textField else { return }
        finishText(commit: true)
    }
}

@MainActor private final class RegionCanvas: NSView {
    private weak var editor: AreaCaptureEditor?
    private let origin: CGPoint
    init(editor: AreaCaptureEditor, screenFrame: CGRect) {
        self.editor = editor
        self.origin = screenFrame.origin
        super.init(frame: CGRect(origin: .zero, size: screenFrame.size))
        setAccessibilityLabel("截图选区与标注")
    }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private func global(_ event: NSEvent) -> CGPoint { window?.convertPoint(toScreen: event.locationInWindow) ?? .zero }
    override func mouseDown(with event: NSEvent) { editor?.beginDrag(global(event)) }
    override func mouseDragged(with event: NSEvent) { editor?.drag(global(event)) }
    override func mouseUp(with event: NSEvent) { editor?.endDrag(global(event)) }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let editor, !editor.editingText else { return super.performKeyEquivalent(with: event) }
        let modifiers = event.modifierFlags.intersection([.control, .command, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if modifiers == [.command, .shift], key == "z" { editor.redo(); return true }
        guard modifiers == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch key {
        case "c": editor.complete(.clipboard)
        case "s": editor.complete(.file)
        case "z": editor.undo()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard let editor, !editor.editingText else { super.keyDown(with: event); return }
        let modifiers = event.modifierFlags.intersection([.control, .command, .option, .shift])
        if modifiers.subtracting([.option, .shift]).isEmpty, let delta = arrowDelta(for: event.keyCode, largeStep: modifiers.contains(.shift)) {
            editor.adjust(by: delta, resizing: modifiers.contains(.option))
            return
        }
        guard modifiers.isEmpty else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 53: editor.cancel()
        case 36, 76: editor.complete(.clipboard)
        case 0: editor.setTool(.arrow)
        case 15: editor.setTool(.rectangle)
        case 11: editor.setTool(.cover)
        case 17: editor.setTool(.text)
        case 45: editor.setTool(.number)
        default: super.keyDown(with: event)
        }
    }

    private func arrowDelta(for key: UInt16, largeStep: Bool) -> CGVector? {
        let step: CGFloat = largeStep ? 10 : 1
        switch key {
        case 123: return CGVector(dx: -step, dy: 0)
        case 124: return CGVector(dx: step, dy: 0)
        case 125: return CGVector(dx: 0, dy: -step)
        case 126: return CGVector(dx: 0, dy: step)
        default: return nil
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let editor, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(dirtyRect)
        let local = editor.selection.offsetBy(dx: -origin.x, dy: -origin.y)
        let veil = NSBezierPath(rect: bounds)
        if !local.isEmpty { veil.appendRect(local); veil.windingRule = .evenOdd }
        NSColor.black.withAlphaComponent(0.37).setFill(); veil.fill()
        if !local.isEmpty {
            ctx.saveGState()
            ctx.clip(to: local)
            if let image = editor.image { ctx.draw(image, in: local) }
            ctx.translateBy(x: local.minX, y: local.minY)
            let imageBounds = CGRect(origin: .zero, size: local.size)
            editor.marks.forEach { $0.draw(in: ctx, bounds: imageBounds) }
            editor.draft?.draw(in: ctx, bounds: imageBounds)
            ctx.restoreGState()
            let frame = NSBezierPath(rect: local.insetBy(dx: 0.5, dy: 0.5))
            NSColor(srgbRed: 0.35, green: 0.96, blue: 0.77, alpha: 1).setStroke()
            frame.lineWidth = 1; frame.stroke()
        }

        let text: String?
        if let error = editor.message { text = error }
        else if editor.phase == .fetching { text = "正在抓取选区…" }
        else if let image = editor.image, bounds.intersects(local) {
            let size = "\(image.width) × \(image.height) px"
            text = editor.canAdjustSelection ? size + "　·　方向键移动　⌥方向键调整尺寸" : size
        }
        else if editor.phase == .selecting && !local.isEmpty {
            text = "\(Int(local.width)) × \(Int(local.height)) pt"
        } else if editor.phase == .selecting && bounds.contains(NSEvent.mouseLocation.offsetFrom(origin)) {
            text = "拖动框选　·　Esc 取消"
        } else { text = nil }
        if let text {
            let style: [NSAttributedString.Key: Any] = [
                .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 13, weight: .medium)
            ]
            let label = text as NSString, size = label.size(withAttributes: style)
            let x = min(max(12, local.isEmpty ? bounds.midX - size.width / 2 : local.minX + 6), max(12, bounds.maxX - size.width - 20))
            let y = min(max(12, local.isEmpty ? bounds.midY : local.maxY + 8), bounds.maxY - size.height - 12)
            let pill = NSRect(x: x-7, y: y-4, width: size.width+14, height: size.height+8)
            NSColor.black.withAlphaComponent(0.8).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 5, yRadius: 5).fill()
            label.draw(at: CGPoint(x: x, y: y), withAttributes: style)
        }
    }
}

private extension CGPoint {
    func offsetFrom(_ origin: CGPoint) -> CGPoint { CGPoint(x: x - origin.x, y: y - origin.y) }
}
