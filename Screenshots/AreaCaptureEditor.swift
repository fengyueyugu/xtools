import AppKit

enum CaptureDestination { case clipboard, file, pin, shelf }

@MainActor private final class CaptureScreenPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor final class AreaCaptureEditor: NSObject {
    enum Phase { case selecting, fetching, editing }
    private enum Picker { case format, border }
    private struct ResizeDrag {
        let region: CGRect
        let cursor: CGPoint
        let corner: CaptureGeometry.Corner
    }
    private struct MarkDrag {
        let index: Int
        let original: CaptureMark
        let cursor: CGPoint
        let visibleAnchor: CGPoint
    }

    static let fileFormats = [("png", "PNG"), ("jpg", "JPEG"), ("tiff", "TIFF")]
    private(set) var phase = Phase.selecting
    private(set) var selection = CGRect.zero
    private(set) var image: CGImage?
    private(set) var imageRegion = CGRect.zero
    private(set) var marks: [CaptureMark] = []
    private(set) var draft: CaptureMark?
    private(set) var tool: MarkupTool = .arrow
    private(set) var message: String?
    private(set) var fileFormat: String
    private(set) var hoveredCorner: CaptureGeometry.Corner?
    private(set) var selectedMark: Int?
    private(set) var imageShadow = false
    private var changes: [CaptureMarkChange] = []
    private var undone: [CaptureMarkChange] = []
    private var anchor: CGPoint?
    private var resizeDrag: ResizeDrag?
    private var markDrag: MarkDrag?
    private var panels: [CaptureScreenPanel] = []
    private var toolbar: NSView?
    private var toolButtons: [MarkupTool: CaptureHUDButton] = [:]
    private var undoButton: NSButton?
    private var redoButton: NSButton?
    private var shadowButton: CaptureHUDButton?
    private var deleteButton: CaptureHUDButton?
    private var formatButton: CaptureHUDButton?
    private var borderButton: CaptureHUDButton?
    private var borderTool = MarkupTool.rectangle
    private var picker: Picker?
    private var pickerView: NSView?
    private var pickerItems: [CaptureHUDButton] = []
    private var pickerFocus = 0
    private var textField: NSTextField?
    private var textPoint: CGPoint?
    private(set) var editingMark: Int?
    private var snapshotTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    var exporting: Bool { exportTask != nil }
    private var observations: [(NotificationCenter, NSObjectProtocol)] = []
    private var completion: CheckedContinuation<Void, Error>?
    private let surfaces: () -> [(NSScreen, CGRect)]
    private let snapshot: (CGRect) async throws -> CGImage
    private let onSelectRegion: ((CGRect) -> Void)?
    private let deliver: (CGImage, CaptureEditDocument, CaptureDestination) async throws -> Void
    private let initialSelection: CGRect?
    private let initialDocument: CaptureEditDocument?
    fileprivate let choosesScrollRegion: Bool
    var editsPin: Bool { initialDocument != nil }
    var editingText: Bool { textField != nil }
    var draggingCorner: CaptureGeometry.Corner? { resizeDrag?.corner }
    var draggingMark: Bool { markDrag != nil }
    var showsCorners: Bool { !editsPin && phase == .editing && draft == nil && !draggingMark && !editingText && pickerView == nil }
    var nextNumber: Int { (marks.lazy.filter { $0.tool == .number }.compactMap { Int($0.caption) }.max() ?? 0) + 1 }

    var markupSize: CGSize { initialDocument?.size ?? selection.size }
    var previewScale: CGSize {
        guard editsPin, !selection.isEmpty else { return CGSize(width: 1, height: 1) }
        return CGSize(width: selection.width / markupSize.width, height: selection.height / markupSize.height)
    }

    private var markBounds: CGRect { CGRect(origin: .zero, size: markupSize) }
    var selectedBounds: CGRect? {
        guard phase == .editing, !editingText, resizeDrag == nil, let selectedMark, marks.indices.contains(selectedMark) else { return nil }
        return marks[selectedMark].editableBounds(in: markBounds)
    }

    var outputSize: CGSize {
        if let image, imageRegion.contains(selection) {
            return CGSize(width: (selection.width * CGFloat(image.width) / imageRegion.width).rounded(),
                          height: (selection.height * CGFloat(image.height) / imageRegion.height).rounded())
        }
        let scale = panels.filter { $0.frame.intersects(selection) }.map(\.backingScaleFactor).max() ?? 1
        return CGSize(width: (selection.width * scale).rounded(), height: (selection.height * scale).rounded())
    }

    var exportSize: CGSize {
        let size = outputSize
        guard imageShadow, markupSize.width > 0, markupSize.height > 0 else { return size }
        let scale = max(size.width / markupSize.width, size.height / markupSize.height)
        let extra = CGFloat(CaptureImageShadow.padding(at: scale) * 2)
        return CGSize(width: size.width + extra, height: size.height + extra)
    }

    var placementHint: String? {
        guard phase == .editing, resizeDrag == nil, !editingText, !choosesScrollRegion else { return nil }
        if let selectedMark, selectedBounds != nil {
            switch marks[selectedMark].tool {
            case .text: return "拖动文字 · 双击编辑 · Delete 删除"
            case .number: return "拖动序号 · Delete 删除"
            default: return "拖动标注 · Delete 删除"
            }
        }
        switch tool {
        case .text: return "文字 · 点按画面输入"
        case .number: return "序号 \(nextNumber) · 点按画面放置"
        default: return nil
        }
    }

    init(surfaces: @escaping () -> [(NSScreen, CGRect)] = { NSScreen.screens.map { ($0, $0.frame) } },
         initialSelection: CGRect? = nil,
         initialMessage: String? = nil,
         initialDocument: CaptureEditDocument? = nil,
         choosesScrollRegion: Bool = false,
         fileFormat: String = "png",
         onSelectRegion: ((CGRect) -> Void)? = nil,
         snapshot: @escaping (CGRect) async throws -> CGImage = {
        try await CaptureRaster.capture($0, excludingApp: ProcessInfo.processInfo.processIdentifier)
    }, deliver: @escaping (CGImage, CaptureEditDocument, CaptureDestination) async throws -> Void) {
        self.surfaces = surfaces
        self.snapshot = snapshot
        self.onSelectRegion = onSelectRegion
        self.deliver = deliver
        self.initialSelection = initialSelection
        self.initialDocument = initialDocument
        self.choosesScrollRegion = choosesScrollRegion
        self.fileFormat = Self.fileFormats.contains(where: { $0.0 == fileFormat }) ? fileFormat : "png"
        self.message = initialMessage
    }

    func run() async throws {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { continuation in
            self.completion = continuation
            let initial = NSEvent.mouseLocation
            // A background menu can open the picker before macOS grants app
            // activation. The panel must still receive Esc before the first click.
            let style: NSWindow.StyleMask = NSApp.isActive || editsPin
                ? [.borderless] : [.borderless, .nonactivatingPanel]
            for (screen, frame) in surfaces() {
                let panel = CaptureScreenPanel(contentRect: frame, styleMask: style,
                                               backing: .buffered, defer: false, screen: screen)
                panel.setFrame(frame, display: false)
                panel.level = editsPin ? .floating : .screenSaver
                panel.hasShadow = editsPin
                if editsPin { panel.title = "编辑钉图" }
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.hidesOnDeactivate = false
                panel.isReleasedWhenClosed = false
                panel.isMovable = false
                panel.acceptsMouseMovedEvents = true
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
                if let initialDocument {
                    image = initialDocument.image
                    imageRegion = initialSelection
                    marks = initialDocument.marks
                    imageShadow = initialDocument.shadow
                    phase = .editing
                    attachToolbar(near: focusPoint)
                    refresh()
                } else { fetch(near: focusPoint) }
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
        exportTask?.cancel()
        exportTask = nil
        snapshotTask?.cancel()
        snapshotTask = nil
        for (center, token) in observations { center.removeObserver(token) }
        observations.removeAll()
        finishText(commit: false)
        clearToolbar()
        for panel in panels { panel.orderOut(nil); panel.contentView = nil; panel.close() }
        panels.removeAll()
        image = nil
        resizeDrag = nil
        markDrag = nil
        selectedMark = nil
        deleteButton?.removeFromSuperview()
        deleteButton = nil
        marks.removeAll()
        changes.removeAll()
        undone.removeAll()
        completion.resume(with: result)
    }

    private func refresh() {
        panels.forEach { $0.contentView?.needsDisplay = true }
        undoButton?.isEnabled = !changes.isEmpty
        redoButton?.isEnabled = !undone.isEmpty
        positionDeleteButton()
    }

    func corner(at point: CGPoint) -> CaptureGeometry.Corner? {
        if let resizeDrag { return resizeDrag.corner }
        guard showsCorners else { return nil }
        return CaptureGeometry.corner(at: point, in: selection)
    }

    func hoverCorner(_ corner: CaptureGeometry.Corner?) {
        guard hoveredCorner != corner else { return }
        hoveredCorner = corner
        refresh()
    }

    func editableMark(at point: CGPoint) -> Int? {
        guard phase == .editing, selection.contains(point), resizeDrag == nil else { return nil }
        let local = localPoint(point)
        let tolerance = 7 / previewScale.width
        for index in marks.indices.reversed() {
            let mark = marks[index]
            if mark.hitTest(local, in: markBounds, tolerance: tolerance) { return index }
            if mark.covers(local) { return nil }
        }
        return nil
    }

    func beginDrag(_ p: CGPoint, clickCount: Int = 1) {
        guard completion != nil, phase != .fetching else { return }
        if closePicker() { return }
        message = nil
        if phase == .selecting {
            anchor = p
            selection = .zero
        } else if let corner = corner(at: p) {
            resizeDrag = ResizeDrag(region: selection, cursor: p, corner: corner)
            toolbar?.isHidden = true
        } else if !choosesScrollRegion, selection.contains(p) {
            guard finishText(commit: true) else { return }
            let local = localPoint(p)
            if let index = editableMark(at: p) {
                selectedMark = index
                if clickCount > 1, marks[index].tool == .text {
                    beginText(at: p, editing: index)
                } else {
                    let mark = marks[index]
                    let visible = mark.editableAnchor(in: markBounds) ?? mark.start
                    markDrag = MarkDrag(index: index, original: mark, cursor: local, visibleAnchor: visible)
                }
                refresh()
                return
            }
            selectedMark = nil
            if tool == .text { beginText(at: p); return }
            if tool == .number {
                append(CaptureMark(tool: .number, start: local, end: local, caption: String(nextNumber)))
                return
            }
            draft = CaptureMark(tool: tool, start: local, end: local)
        }
        refresh()
    }

    func drag(_ p: CGPoint) {
        if let resizeDrag {
            let delta = CGVector(dx: p.x - resizeDrag.cursor.x, dy: p.y - resizeDrag.cursor.y)
            let resized = CaptureGeometry.resize(resizeDrag.region, corner: resizeDrag.corner, by: delta, within: panels.map(\.frame))
            if selection != resized {
                let damage = selection.union(resized).insetBy(dx: -30, dy: -38)
                selection = resized
                let labelRoom = CGRect(x: damage.minX, y: damage.minY, width: max(damage.width, 260), height: damage.height)
                invalidate(labelRoom)
            }
        } else if let markDrag {
            let current = localPoint(p)
            let dx = current.x - markDrag.cursor.x, dy = current.y - markDrag.cursor.y
            let bounds = CGRect(origin: .zero, size: CGSize(width: max(0, markupSize.width - 1), height: max(0, markupSize.height - 1)))
            let origin = markDrag.original.start
            let clamped = CaptureGeometry.point(CGPoint(x: markDrag.visibleAnchor.x + dx, y: markDrag.visibleAnchor.y + dy), inside: bounds)
            let moves = hypot(dx * previewScale.width, dy * previewScale.height) >= 2
            let moved: CaptureMark
            if !moves { moved = markDrag.original }
            else if markDrag.original.isEditableLabel {
                moved = markDrag.original.translated(x: clamped.x - origin.x, y: clamped.y - origin.y)
            } else {
                let shape = CaptureGeometry.rect(between: origin, and: markDrag.original.end)
                let x = min(max(0, markBounds.maxX - shape.maxX), max(min(0, markBounds.minX - shape.minX), dx))
                let y = min(max(0, markBounds.maxY - shape.maxY), max(min(0, markBounds.minY - shape.minY), dy))
                moved = markDrag.original.translated(x: x, y: y)
            }
            if marks[markDrag.index] == moved { return }
            let oldBounds = marks[markDrag.index].editableBounds(in: markBounds)
            marks[markDrag.index] = moved
            let newBounds = moved.editableBounds(in: markBounds)
            let damage = (oldBounds ?? .null).union(newBounds ?? .null)
            if !damage.isNull { invalidate(displayRect(damage).insetBy(dx: -5, dy: -5)) }
        } else if phase == .selecting, let anchor {
            selection = CaptureGeometry.rect(between: anchor, and: p).integral
            refresh()
        } else if phase == .editing, var mark = draft {
            let oldBounds = CaptureGeometry.rect(between: mark.start, and: mark.end)
            let destination = localPoint(p)
            mark.end = mark.tool == .circle ? CaptureGeometry.circleEnd(from: mark.start, toward: destination, within: markBounds)
                : destination
            draft = mark
            let newBounds = CaptureGeometry.rect(between: mark.start, and: mark.end)
            // Only repaint the growing/shrinking stroke; the frozen image can be multi-display Retina.
            let region = displayRect(oldBounds.union(newBounds)).insetBy(dx: -20, dy: -20)
            invalidate(region)
        }
    }

    private func invalidate(_ region: CGRect) {
        for panel in panels where panel.frame.intersects(region) {
            panel.contentView?.setNeedsDisplay(panel.convertFromScreen(region.intersection(panel.frame)))
        }
    }

    func endDrag(_ p: CGPoint) {
        if let resizeDrag {
            drag(p)
            self.resizeDrag = nil
            if selection == resizeDrag.region {
                toolbar?.isHidden = false
                refresh()
            } else { fetch(near: p, preservingImage: true) }
        } else if let markDrag {
            drag(p)
            self.markDrag = nil
            let edited = marks[markDrag.index]
            if edited != markDrag.original {
                record(CaptureMarkChange(index: markDrag.index, before: markDrag.original, after: edited))
            } else { refresh() }
        } else if phase == .selecting, anchor != nil {
            drag(p)
            anchor = nil
            guard selection.width >= 3 && selection.height >= 3 else {
                selection = .zero; refresh(); return
            }
            if let onSelectRegion {
                let confirmed = selection
                onSelectRegion(confirmed)
                finish(.success(()))
                return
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

    private func fetch(near point: CGPoint, debounced: Bool = false, preservingImage: Bool = false) {
        snapshotTask?.cancel()
        let previous = image
        let original = imageRegion
        phase = .fetching
        if !preservingImage { image = nil }
        hoveredCorner = nil
        clearToolbar()
        refresh()
        let rect = selection
        snapshotTask = Task { [weak self, snapshot] in
            do {
                if debounced { try await Task.sleep(for: .milliseconds(24)) }
                let bitmap: CGImage
                if preservingImage, let previous {
                    let fresh = original.contains(rect) ? nil : try await snapshot(rect)
                    try Task.checkCancellation()
                    bitmap = try await CaptureWorker.shared.run {
                        try CaptureRaster.reframe(previous, from: original, to: rect, adding: fresh)
                    }
                } else { bitmap = try await snapshot(rect) }
                guard let self, !Task.isCancelled, self.completion != nil else { return }
                if previous != nil || !original.isEmpty {
                    let dx = original.minX - rect.minX, dy = original.minY - rect.minY
                    self.marks = self.marks.map { $0.translated(x: dx, y: dy) }
                    self.changes = self.changes.map { $0.translated(x: dx, y: dy) }
                    self.undone = self.undone.map { $0.translated(x: dx, y: dy) }
                }
                self.image = bitmap
                self.imageRegion = rect
                self.phase = .editing
                self.attachToolbar(near: point)
                self.refresh()
            } catch {
                guard let self, !Task.isCancelled, self.completion != nil else { return }
                if preservingImage, let previous {
                    self.selection = original
                    self.image = previous
                    self.phase = .editing
                    self.message = error.localizedDescription
                    self.attachToolbar(near: point)
                    self.refresh()
                } else { self.finish(.failure(error)) }
            }
        }
    }

    func adjust(by delta: CGVector, resizing: Bool) {
        guard !exporting, !editsPin, phase != .selecting, resizeDrag == nil, !draggingMark, draft == nil, !editingText,
              resizing || (marks.isEmpty && undone.isEmpty) else { return }
        guard let rect = CaptureGeometry.nudge(selection, by: delta, resizing: resizing, within: panels.map(\.frame)) else { return }
        selection = rect
        fetch(near: CGPoint(x: rect.midX, y: rect.midY), debounced: true, preservingImage: resizing)
    }

    private func append(_ mark: CaptureMark) {
        let change = CaptureMarkChange(index: marks.count, before: nil, after: mark)
        marks.append(mark)
        record(change)
    }

    private func record(_ change: CaptureMarkChange) {
        changes.append(change)
        undone.removeAll()
        refresh()
    }

    private func beginText(at point: CGPoint, editing index: Int? = nil) {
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
        if let index { field.stringValue = marks[index].caption }
        canvas.addSubview(field)
        textPoint = index.map { marks[$0].start } ?? localPoint(point)
        editingMark = index
        textField = field
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        if index != nil, let fieldEditor = field.currentEditor() {
            fieldEditor.selectedRange = NSRange(location: 0, length: (fieldEditor.string as NSString).length)
        }
        refresh()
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
        let editing = editingMark
        textField = nil
        textPoint = nil
        editingMark = nil
        field.delegate = nil
        field.window?.makeFirstResponder(field.superview)
        field.removeFromSuperview()
        message = nil
        if commit, let editing {
            let old = marks[editing]
            if value.isEmpty { removeMark(at: editing) }
            else {
                var revised = old
                revised.caption = String(value.prefix(100))
                if revised != old {
                    marks[editing] = revised
                    record(CaptureMarkChange(index: editing, before: old, after: revised))
                }
            }
        } else if commit, !value.isEmpty {
            append(CaptureMark(tool: .text, start: point, end: point, caption: String(value.prefix(100))))
        }
        refresh()
        return true
    }

    private func localPoint(_ p: CGPoint) -> CGPoint {
        let clamped = CaptureGeometry.point(p, inside: selection)
        return CGPoint(x: (clamped.x - selection.minX) / previewScale.width,
                       y: (clamped.y - selection.minY) / previewScale.height)
    }

    private func displayRect(_ model: CGRect) -> CGRect {
        let scale = previewScale
        return CGRect(x: selection.minX + model.minX * scale.width, y: selection.minY + model.minY * scale.height,
                      width: model.width * scale.width, height: model.height * scale.height)
    }

    func setTool(_ newTool: MarkupTool) {
        guard resizeDrag == nil, !draggingMark, !choosesScrollRegion else { return }
        guard finishText(commit: true) else { return }
        closePicker()
        tool = newTool
        if newTool.isBorder { borderTool = newTool }
        selectedMark = nil
        message = nil
        updateToolSelection()
        refresh()
    }

    private func updateToolSelection() {
        for (kind, button) in toolButtons {
            button.state = kind == tool ? .on : .off
            styleSelection(button, on: kind == tool)
            button.setAccessibilityValue(kind == tool ? "已选择" : "未选择")
        }
        if let borderButton {
            borderButton.image = borderTool.borderGlyph.image(disclosure: true)
            styleSelection(borderButton, on: tool.isBorder || picker == .border)
            borderButton.setAccessibilityValue(borderTool.borderLabel)
            borderButton.toolTip = "边框形状 · \(borderTool.borderLabel) (R)"
        }
    }

    private func styleSelection(_ button: CaptureHUDButton, on: Bool) {
        button.contentTintColor = on ? .systemMint : .white
        button.fill = on ? NSColor.systemMint.withAlphaComponent(0.18) : .clear
        if !button.title.isEmpty {
            button.attributedTitle = NSAttributedString(string: button.title, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: on ? NSColor.systemMint : NSColor.white
            ])
        }
    }

    @objc private func arrow() { setTool(.arrow) }
    func selectBorderTool() { setTool(borderTool) }
    @objc private func cover() { setTool(.cover) }
    @objc private func text() { setTool(.text) }
    @objc private func number() { setTool(.number) }
    @objc private func toggleImageShadow() {
        guard phase == .editing, resizeDrag == nil, !draggingMark, finishText(commit: true) else { return }
        closePicker()
        imageShadow.toggle()
        if let shadowButton {
            styleSelection(shadowButton, on: imageShadow)
            shadowButton.setAccessibilityValue(imageShadow ? "已开启" : "已关闭")
        }
        message = nil
        refresh()
    }

    @objc func deleteSelectedMark() {
        guard !draggingMark, let selectedMark, selectedBounds != nil else { return }
        removeMark(at: selectedMark)
    }

    private func removeMark(at index: Int) {
        let removed = marks.remove(at: index)
        selectedMark = nil
        record(CaptureMarkChange(index: index, before: removed, after: nil))
    }

    private func positionDeleteButton() {
        guard !draggingMark, pickerView == nil, let mark = selectedBounds else {
            deleteButton?.isHidden = true
            return
        }
        let global = displayRect(mark)
        guard let panel = panels.first(where: { $0.frame.contains(CGPoint(x: global.midX, y: global.midY)) }),
              let canvas = panel.contentView else {
            deleteButton?.isHidden = true
            return
        }
        let control: CaptureHUDButton
        if let deleteButton { control = deleteButton }
        else {
            control = hudButton("删除标注 (Delete)", glyph: .close, action: #selector(deleteSelectedMark))
            control.appearance = NSAppearance(named: .darkAqua)
            control.fill = NSColor(white: 0.10, alpha: 0.96)
            control.layer?.borderColor = NSColor.white.withAlphaComponent(0.38).cgColor
            control.layer?.borderWidth = 1
            deleteButton = control
        }
        if control.superview !== canvas {
            control.removeFromSuperview()
            canvas.addSubview(control)
        }
        let local = panel.convertFromScreen(global)
        let size: CGFloat = 22
        let x = local.maxX + size + 5 <= canvas.bounds.maxX ? local.maxX + 4 : max(1, local.minX - size - 4)
        let y = min(canvas.bounds.maxY - size - 1, max(1, local.maxY - size))
        control.frame = CGRect(x: x, y: y, width: size, height: size)
        control.isHidden = false
    }

    @objc func undo() {
        guard resizeDrag == nil, !draggingMark, finishText(commit: true) else { return }
        closePicker()
        guard let change = changes.popLast() else { return }
        change.applying(to: &marks, forward: false)
        undone.append(change)
        selectedMark = nil
        message = nil
        refresh()
    }
    @objc func redo() {
        guard resizeDrag == nil, !draggingMark, finishText(commit: true) else { return }
        closePicker()
        guard let change = undone.popLast() else { return }
        change.applying(to: &marks, forward: true)
        changes.append(change)
        selectedMark = nil
        message = nil
        refresh()
    }
    @objc private func reselect() {
        guard !editsPin, phase == .editing, resizeDrag == nil, !draggingMark else { return }
        finishText(commit: false)
        clearToolbar()
        marks.removeAll(); changes.removeAll(); undone.removeAll(); draft = nil; image = nil; selection = .zero; message = nil
        selectedMark = nil
        imageRegion = .zero
        hoveredCorner = nil
        phase = .selecting
        refresh()
    }

    @objc private func cancelButton() { cancel() }
    @objc private func copyButton() { complete(.clipboard) }
    @objc private func saveButton() { complete(.file) }
    @objc private func pinButton() { complete(.pin) }
    @objc private func shelfButton() { complete(.shelf) }

    func escape() {
        if exporting { cancel(); return }
        if closePicker() { return }
        if let markDrag {
            marks[markDrag.index] = markDrag.original
            self.markDrag = nil
            refresh()
        } else if let resizeDrag {
            selection = resizeDrag.region
            self.resizeDrag = nil
            hoveredCorner = nil
            toolbar?.isHidden = false
            refresh()
        } else if selectedMark != nil {
            selectedMark = nil
            refresh()
        } else { cancel() }
    }

    func complete(_ destination: CaptureDestination) {
        guard phase == .editing, resizeDrag == nil, !draggingMark, draft == nil, let image else { return }
        guard finishText(commit: true) else { return }
        closePicker()
        let size = markupSize, annotations = marks, shadow = imageShadow
        phase = .fetching
        toolbar?.isHidden = true
        message = "正在生成成品，Esc 取消"
        exportTask = Task { [weak self] in
            do {
                let (document, output) = try await CaptureWorker.shared.run {
                    let document = try CaptureEditDocument(image: image, size: size, marks: annotations, shadow: shadow)
                    return (document, try document.rendered())
                }
                guard let self, self.completion != nil, !Task.isCancelled else { return }
                try await self.deliver(output, document, destination)
                self.finish(.success(()))
            } catch {
                guard let self, self.completion != nil, !Task.isCancelled else { return }
                self.exportTask = nil
                self.phase = .editing
                self.toolbar?.isHidden = false
                self.message = destination == .file && !self.editsPin ? "保存失败，可改用复制。 " + error.localizedDescription : error.localizedDescription
                self.refresh()
            }
        }
        refresh()
    }

    private func clearToolbar() {
        closePicker()
        toolbar?.removeFromSuperview()
        toolbar = nil
        toolButtons.removeAll()
        undoButton = nil
        redoButton = nil
        shadowButton = nil
        formatButton = nil
        borderButton = nil
    }

    private var formatTitle: String {
        Self.fileFormats.first(where: { $0.0 == fileFormat })?.1 ?? "PNG"
    }

    @discardableResult
    private func closePicker() -> Bool {
        guard let pickerView else { return false }
        pickerView.removeFromSuperview()
        self.pickerView = nil
        picker = nil
        pickerItems.removeAll()
        if let formatButton { styleSelection(formatButton, on: false) }
        if let borderButton { styleSelection(borderButton, on: tool.isBorder) }
        refresh()
        return true
    }

    @objc private func selectFileFormat() { showPicker(.format) }
    @objc private func selectBorderShape() { showPicker(.border) }

    private func showPicker(_ kind: Picker) {
        if picker == kind { closePicker(); return }
        closePicker()
        guard !draggingMark, finishText(commit: true) else { return }
        guard let button = kind == .format ? formatButton : borderButton,
              let canvas = button.window?.contentView else { return }
        let options: [(String, CaptureGlyph?)]
        switch kind {
        case .format:
            options = Self.fileFormats.map { ($0.1, $0.0 == fileFormat ? .check : nil) }
            pickerFocus = Self.fileFormats.firstIndex(where: { $0.0 == fileFormat }) ?? 0
        case .border:
            options = MarkupTool.borders.map { ($0.borderLabel, $0.borderGlyph) }
            pickerFocus = MarkupTool.borders.firstIndex(of: borderTool) ?? 0
        }
        let position = canvas.convert(button.bounds, from: button)
        let size = CGSize(width: 104, height: 12 + 28 * options.count)
        let x = min(max(8, position.midX - size.width / 2), canvas.bounds.maxX - size.width - 8)
        let above = position.maxY + 10
        let y = above + size.height <= canvas.bounds.maxY - 8 ? above : max(8, position.minY - size.height - 10)
        let list = hud(frame: CGRect(origin: CGPoint(x: x, y: y), size: size))
        list.setAccessibilityLabel(kind == .format ? "截图文件格式" : "边框形状")
        for (index, option) in options.enumerated() {
            let item = hudButton(option.0, glyph: option.1, action: #selector(applyPickerItem(_:)), title: option.0)
            item.tag = index
            item.frame = CGRect(x: 4, y: size.height - 32 - CGFloat(index) * 28, width: 96, height: 28)
            list.addSubview(item)
            pickerItems.append(item)
            styleSelection(item, on: index == pickerFocus)
        }
        canvas.addSubview(list)
        pickerView = list
        picker = kind
        styleSelection(button, on: true)
        hoverCorner(nil)
        refresh()
    }

    @objc private func applyPickerItem(_ sender: NSButton) {
        guard let picker, pickerItems.indices.contains(sender.tag) else { return }
        closePicker()
        if picker == .border {
            setTool(MarkupTool.borders[sender.tag])
            return
        }
        fileFormat = Self.fileFormats[sender.tag].0
        if let formatButton {
            formatButton.title = formatTitle
            formatButton.setAccessibilityValue(formatTitle)
            styleSelection(formatButton, on: false)
        }
    }

    func handlePickerKey(_ key: UInt16) -> Bool {
        guard pickerView != nil else { return false }
        switch key {
        case 53: closePicker()
        case 36, 76: applyPickerItem(pickerItems[pickerFocus])
        case 125, 126:
            pickerFocus = (pickerFocus + (key == 125 ? 1 : -1) + pickerItems.count) % pickerItems.count
            for (index, item) in pickerItems.enumerated() { styleSelection(item, on: index == pickerFocus) }
        default: break
        }
        return true
    }

    private func hud(frame: CGRect = .zero) -> NSView {
        let view = NSView(frame: frame)
        view.appearance = NSAppearance(named: .darkAqua)
        view.wantsLayer = true
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        view.layer?.backgroundColor = NSColor(white: 0.10, alpha: opaque ? 1 : 0.96).cgColor
        view.layer?.cornerRadius = 12
        view.layer?.borderWidth = 1
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        view.layer?.borderColor = NSColor.white.withAlphaComponent(contrast ? 0.38 : 0.15).cgColor
        return view
    }

    private func hudButton(_ label: String, glyph: CaptureGlyph?, action: Selector, title: String = "") -> CaptureHUDButton {
        let button = CaptureHUDButton(frame: .zero)
        button.title = title
        button.target = self
        button.action = action
        button.image = glyph?.image()
        button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.setButtonType(.momentaryPushIn)
        button.refusesFirstResponder = true
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.wantsLayer = true
        button.layer?.cornerRadius = 6
        styleSelection(button, on: false)
        return button
    }

    private func attachToolbar(near point: CGPoint) {
        let panel = panels.first { $0.frame.contains(point) }
            ?? panels.max(by: { a, b in
                let lhs = a.frame.intersection(selection), rhs = b.frame.intersection(selection)
                return lhs.width * lhs.height < rhs.width * rhs.height
            })
        guard let panel, let canvas = panel.contentView else { return }
        let stack = NSStackView()
        let compact = panel.frame.width < 650
        stack.orientation = .horizontal; stack.alignment = .centerY; stack.spacing = compact ? 1 : 3
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 6)
        func control(_ label: String, _ glyph: CaptureGlyph?, _ selector: Selector, text: String = "", width: CGFloat = 27) -> CaptureHUDButton {
            let button = hudButton(label, glyph: glyph, action: selector, title: text)
            NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: width),
                                         button.heightAnchor.constraint(equalToConstant: 28)])
            stack.addArrangedSubview(button)
            return button
        }
        func divider() {
            let line = NSView()
            line.wantsLayer = true
            line.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.15).cgColor
            line.widthAnchor.constraint(equalToConstant: 1).isActive = true
            line.heightAnchor.constraint(equalToConstant: 16).isActive = true
            stack.addArrangedSubview(line)
        }
        if !choosesScrollRegion {
            toolButtons[.arrow] = control("画箭头 (A)", .arrow, #selector(arrow))
            borderButton = control("边框形状", nil, #selector(selectBorderShape), width: 39)
            toolButtons[.cover] = control("实心遮盖 (B)", .cover, #selector(cover))
            toolButtons[.text] = control("文字 (T)", .text, #selector(text))
            toolButtons[.number] = control("步骤序号 (N)", .number, #selector(number))
            divider()
            let shadow = control("图片阴影", .shadow, #selector(toggleImageShadow))
            styleSelection(shadow, on: imageShadow)
            shadow.setAccessibilityValue(imageShadow ? "已开启" : "已关闭")
            shadowButton = shadow
            divider()
            undoButton = control("撤销上一次标注 (⌘Z)", .undo, #selector(undo))
            redoButton = control("重做上一次标注 (⇧⌘Z)", .redo, #selector(redo))
            divider()
        }
        if !editsPin { _ = control("重新框选", .reselect, #selector(reselect)) }
        _ = control("取消 (Esc)", .close, #selector(cancelButton))
        if choosesScrollRegion {
            _ = control("开始长截图 (Return)", .scroll, #selector(copyButton), text: "开始长截图", width: 99)
        } else if editsPin {
            let done = control("完成编辑 (Return)", nil, #selector(saveButton), text: "完成", width: 50)
            stylePrimary(done)
        } else {
            divider()
            let format = control("保存格式", .disclosure, #selector(selectFileFormat), text: formatTitle, width: 58)
            format.imagePosition = .imageTrailing
            format.setAccessibilityValue(formatTitle)
            formatButton = format
            _ = control("保存到设置的目录 (⌘S)", nil, #selector(saveButton), text: "保存", width: 38)
            let pin = control("钉图 (⌘P)", nil, #selector(pinButton), text: compact ? "" : "钉图", width: compact ? 27 : 56)
            pin.image = NSImage(systemSymbolName: "pin", accessibilityDescription: nil)
            let shelf = control("放入暂存架 (⌘J)", nil, #selector(shelfButton), text: compact ? "" : "暂存架", width: compact ? 27 : 69)
            shelf.image = NSImage(systemSymbolName: "tray.and.arrow.down", accessibilityDescription: nil)
            let copy = control("复制到剪贴板 (Return)", nil, #selector(copyButton), text: "复制", width: 43)
            stylePrimary(copy)
        }
        let bar = hud()
        bar.setAccessibilityElement(false)
        let size = NSSize(width: ceil(stack.fittingSize.width), height: 38)
        let frame = CaptureGeometry.toolbarFrame(selection: selection, visible: panel.frame.intersection(panel.screen?.visibleFrame ?? panel.frame), size: size)
        bar.frame = panel.convertFromScreen(frame)
        stack.frame = bar.bounds
        stack.autoresizingMask = [.width, .height]
        bar.addSubview(stack)
        canvas.addSubview(bar)
        toolbar = bar
        updateToolSelection()
    }

    private func stylePrimary(_ button: CaptureHUDButton) {
        button.fill = NSColor(srgbRed: 0.69, green: 0.92, blue: 0.85, alpha: 1)
        button.attributedTitle = NSAttributedString(string: button.title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor(white: 0.09, alpha: 1)
        ])
    }
}

@MainActor private final class CaptureHUDButton: NSButton {
    var fill = NSColor.clear { didSet { updateFill() } }
    private var hovering = false
    private var pointer: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointer { removeTrackingArea(pointer) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        pointer = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; updateFill() }
    override func mouseExited(with event: NSEvent) { hovering = false; updateFill() }
    override func highlight(_ flag: Bool) { super.highlight(flag); updateFill() }

    private func updateFill() {
        let color: NSColor
        if fill.alphaComponent == 0 {
            let emphasis: CGFloat = isHighlighted ? 0.18 : hovering ? 0.09 : 0
            color = NSColor.white.withAlphaComponent(isEnabled ? emphasis : 0)
        } else if isHighlighted {
            color = fill.blended(withFraction: 0.15, of: .black) ?? fill
        } else { color = fill }
        layer?.backgroundColor = color.cgColor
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
    private var pointerTracking: NSTrackingArea?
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
    override func mouseDown(with event: NSEvent) { editor?.beginDrag(global(event), clickCount: event.clickCount); updatePointer(event) }
    override func mouseDragged(with event: NSEvent) { editor?.drag(global(event)); updatePointer(event) }
    override func mouseUp(with event: NSEvent) { editor?.endDrag(global(event)); updatePointer(event) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking { removeTrackingArea(pointerTracking) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate,
                                            .activeInActiveApp, .inVisibleRect, .enabledDuringMouseDrag],
                                  owner: self)
        pointerTracking = area
        addTrackingArea(area)
    }

    override func cursorUpdate(with event: NSEvent) { updatePointer(event) }
    override func mouseMoved(with event: NSEvent) { updatePointer(event) }
    override func mouseEntered(with event: NSEvent) { updatePointer(event) }
    override func mouseExited(with event: NSEvent) {
        if editor?.draggingCorner == nil { editor?.hoverCorner(nil) }
    }

    private func updatePointer(_ event: NSEvent) {
        guard let editor, window != nil else { return }
        let point = global(event)
        if let corner = editor.draggingCorner {
            corner.cursor.set()
        } else if editor.draggingMark {
            NSCursor.closedHand.set()
        } else if hitTest(event.locationInWindow) !== self {
            editor.hoverCorner(nil)
            if !editor.editingText { NSCursor.arrow.set() }
        } else {
            let corner = editor.corner(at: point)
            editor.hoverCorner(corner)
            if let corner { corner.cursor.set() }
            else if !editor.editingText, editor.editableMark(at: point) != nil { NSCursor.openHand.set() }
            else if editor.tool == .text, editor.selection.contains(point) { NSCursor.iBeam.set() }
            else { NSCursor.crosshair.set() }
        }
    }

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
        case "c" where !editor.editsPin: editor.complete(.clipboard)
        case "p" where !editor.editsPin && !editor.choosesScrollRegion: editor.complete(.pin)
        case "j" where !editor.editsPin && !editor.choosesScrollRegion: editor.complete(.shelf)
        case "s": editor.complete(.file)
        case "z": editor.undo()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard let editor, !editor.editingText else { super.keyDown(with: event); return }
        if editor.exporting { if event.keyCode == 53 { editor.cancel() }; return }
        if editor.handlePickerKey(event.keyCode) { return }
        let modifiers = event.modifierFlags.intersection([.control, .command, .option, .shift])
        if modifiers.subtracting([.option, .shift]).isEmpty, let delta = arrowDelta(for: event.keyCode, largeStep: modifiers.contains(.shift)) {
            editor.adjust(by: delta, resizing: modifiers.contains(.option))
            return
        }
        guard modifiers.isEmpty else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 53: editor.escape()
        case 36, 76: editor.complete(.clipboard)
        case 51, 117: editor.deleteSelectedMark()
        case 0: editor.setTool(.arrow)
        case 15: editor.selectBorderTool()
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
        if editor.editsPin {
            NSColor(white: 0.12, alpha: 0.98).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
        } else {
            let veil = NSBezierPath(rect: bounds)
            if !local.isEmpty { veil.appendRect(local); veil.windingRule = .evenOdd }
            NSColor.black.withAlphaComponent(0.37).setFill()
            veil.fill()
        }
        if !local.isEmpty {
            let scale = editor.previewScale
            if editor.imageShadow {
                ctx.saveGState()
                CaptureImageShadow.apply(to: ctx, scale: min(scale.width, scale.height))
                ctx.setFillColor(CGColor(gray: 0, alpha: 1))
                ctx.fill(local)
                ctx.restoreGState()
            }
            ctx.saveGState()
            ctx.clip(to: local)
            if let image = editor.image { ctx.draw(image, in: editor.imageRegion.offsetBy(dx: -origin.x, dy: -origin.y)) }
            ctx.translateBy(x: local.minX, y: local.minY)
            ctx.scaleBy(x: scale.width, y: scale.height)
            let imageBounds = CGRect(origin: .zero, size: editor.markupSize)
            let dx = (editor.imageRegion.minX - editor.selection.minX) / scale.width
            let dy = (editor.imageRegion.minY - editor.selection.minY) / scale.height
            for (index, mark) in editor.marks.enumerated() where index != editor.editingMark {
                mark.translated(x: dx, y: dy).draw(in: ctx, bounds: imageBounds)
            }
            editor.draft?.draw(in: ctx, bounds: imageBounds)
            if let selected = editor.selectedBounds {
                let outline = NSBezierPath(roundedRect: selected.insetBy(dx: -2, dy: -2), xRadius: 7, yRadius: 7)
                NSColor.systemMint.setStroke()
                outline.lineWidth = 1.25
                outline.stroke()
            }
            ctx.restoreGState()
            let frame = NSBezierPath(rect: local.insetBy(dx: 0.5, dy: 0.5))
            NSColor(srgbRed: 0.67, green: 0.93, blue: 0.85, alpha: 1).setStroke()
            frame.lineWidth = 1; frame.stroke()
            if editor.showsCorners { drawHandles(in: local, highlighted: editor.draggingCorner ?? editor.hoveredCorner) }
        }

        let text: String?
        if let error = editor.message { text = error }
        else if !local.isEmpty && !bounds.intersects(local) { text = nil }
        else if editor.phase == .fetching { text = editor.image == nil ? "正在抓取选区…" : "正在更新选区…" }
        else if editor.draggingCorner != nil {
            let size = editor.exportSize
            text = "\(Int(size.width)) × \(Int(size.height)) px"
        }
        else if editor.image != nil, bounds.intersects(local) {
            let pixels = editor.exportSize
            let size = (editor.editsPin ? "编辑钉图 · " : "") + "\(Int(pixels.width)) × \(Int(pixels.height)) px"
                + (editor.imageShadow ? " · 阴影" : "")
            if let hint = editor.placementHint { text = size + "　·　" + hint }
            else { text = editor.hoveredCorner == nil ? size : size + "　·　拖动调整" }
        }
        else if editor.phase == .selecting && !local.isEmpty {
            text = "\(Int(local.width)) × \(Int(local.height)) pt"
        } else if editor.phase == .selecting && bounds.contains(NSEvent.mouseLocation.offsetFrom(origin)) {
            text = "拖动框选　·　Esc 取消"
        } else { text = nil }
        if let text {
            let style: [NSAttributedString.Key: Any] = [
                .foregroundColor: NSColor.white, .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            ]
            let label = text as NSString, size = label.size(withAttributes: style)
            let x = min(max(12, local.isEmpty ? bounds.midX - size.width / 2 : local.minX + 18), max(12, bounds.maxX - size.width - 20))
            let y = min(max(12, local.isEmpty ? bounds.midY : local.maxY + 8), bounds.maxY - size.height - 12)
            let pill = NSRect(x: x-7, y: y-4, width: size.width+14, height: size.height+8)
            NSColor.black.withAlphaComponent(0.8).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 5, yRadius: 5).fill()
            label.draw(at: CGPoint(x: x, y: y), withAttributes: style)
        }
    }

    private func drawHandles(in rect: CGRect, highlighted: CaptureGeometry.Corner?) {
        let length = min(10, rect.width / 3, rect.height / 3)
        for corner in CaptureGeometry.Corner.allCases {
            let point = corner.point(in: rect)
            let x = corner.isLeft ? length : -length
            let y = corner.isTop ? -length : length
            let path = NSBezierPath()
            path.move(to: CGPoint(x: point.x, y: point.y + y))
            path.line(to: point)
            path.line(to: CGPoint(x: point.x + x, y: point.y))
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            NSColor.black.withAlphaComponent(0.58).setStroke()
            path.lineWidth = 4
            path.stroke()
            (corner == highlighted ? NSColor.systemMint : NSColor.white).setStroke()
            path.lineWidth = corner == highlighted ? 3 : 2
            path.stroke()
        }
    }
}

private extension CGPoint {
    func offsetFrom(_ origin: CGPoint) -> CGPoint { CGPoint(x: x - origin.x, y: y - origin.y) }
}
