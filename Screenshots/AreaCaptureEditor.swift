import AppKit

enum CaptureDestination { case clipboard, file }

@MainActor private final class CaptureScreenPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor final class AreaCaptureEditor: NSObject {
    enum Phase { case selecting, fetching, editing }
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
    private var formatList: NSView?
    private var formatItems: [CaptureHUDButton] = []
    private var formatFocus = 0
    private var textField: NSTextField?
    private var textPoint: CGPoint?
    private(set) var editingMark: Int?
    private var snapshotTask: Task<Void, Never>?
    private var observations: [(NotificationCenter, NSObjectProtocol)] = []
    private var completion: CheckedContinuation<Void, Error>?
    private let surfaces: () -> [(NSScreen, CGRect)]
    private let snapshot: (CGRect) async throws -> CGImage
    private let deliver: (CGImage, CGSize, CaptureDestination) throws -> Void
    private let initialSelection: CGRect?
    private let choosesScrollRegion: Bool
    var editingText: Bool { textField != nil }
    var draggingCorner: CaptureGeometry.Corner? { resizeDrag?.corner }
    var draggingMark: Bool { markDrag != nil }
    var showsCorners: Bool { phase == .editing && draft == nil && !draggingMark && !editingText && formatList == nil }
    var nextNumber: Int { (marks.lazy.filter { $0.tool == .number }.compactMap { Int($0.caption) }.max() ?? 0) + 1 }

    private var markBounds: CGRect { CGRect(origin: .zero, size: selection.size) }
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
        guard imageShadow, selection.width > 0, selection.height > 0 else { return size }
        let scale = max(size.width / selection.width, size.height / selection.height)
        let extra = CGFloat(CaptureImageShadow.padding(at: scale) * 2)
        return CGSize(width: size.width + extra, height: size.height + extra)
    }

    var placementHint: String? {
        guard phase == .editing, resizeDrag == nil, !editingText, !choosesScrollRegion else { return nil }
        if let selectedMark, selectedBounds != nil {
            return marks[selectedMark].tool == .text ? "拖动文字 · 双击编辑 · Delete 删除" : "拖动序号 · Delete 删除"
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
         choosesScrollRegion: Bool = false,
         fileFormat: String = "png",
         snapshot: @escaping (CGRect) async throws -> CGImage = {
        try await CaptureRaster.capture($0, excludingApp: ProcessInfo.processInfo.processIdentifier)
    }, deliver: @escaping (CGImage, CGSize, CaptureDestination) throws -> Void) {
        self.surfaces = surfaces
        self.snapshot = snapshot
        self.deliver = deliver
        self.initialSelection = initialSelection
        self.choosesScrollRegion = choosesScrollRegion
        self.fileFormat = Self.fileFormats.contains(where: { $0.0 == fileFormat }) ? fileFormat : "png"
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
        for index in marks.indices.reversed() {
            let mark = marks[index]
            if mark.tool == .cover, CaptureGeometry.rect(between: mark.start, and: mark.end).contains(local) { return nil }
            if mark.editableBounds(in: markBounds)?.contains(local) == true { return index }
        }
        return nil
    }

    func beginDrag(_ p: CGPoint, clickCount: Int = 1) {
        guard completion != nil, phase != .fetching else { return }
        if closeFormatList() { return }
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
                } else if let visible = marks[index].editableAnchor(in: markBounds) {
                    markDrag = MarkDrag(index: index, original: marks[index], cursor: p, visibleAnchor: visible)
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
            let dx = p.x - markDrag.cursor.x, dy = p.y - markDrag.cursor.y
            let bounds = CGRect(origin: .zero, size: CGSize(width: max(0, selection.width - 1), height: max(0, selection.height - 1)))
            let origin = markDrag.original.start
            let clamped = CaptureGeometry.point(CGPoint(x: markDrag.visibleAnchor.x + dx, y: markDrag.visibleAnchor.y + dy), inside: bounds)
            let moved = hypot(dx, dy) >= 2
                ? markDrag.original.translated(x: clamped.x - origin.x, y: clamped.y - origin.y)
                : markDrag.original
            if marks[markDrag.index] == moved { return }
            let oldBounds = marks[markDrag.index].editableBounds(in: markBounds)
            marks[markDrag.index] = moved
            let newBounds = moved.editableBounds(in: markBounds)
            let damage = (oldBounds ?? .null).union(newBounds ?? .null)
            if !damage.isNull { invalidate(damage.insetBy(dx: -5, dy: -5).offsetBy(dx: selection.minX, dy: selection.minY)) }
        } else if phase == .selecting, let anchor {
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
                    bitmap = try CaptureRaster.reframe(previous, from: original, to: rect, adding: fresh)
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
        guard phase != .selecting, resizeDrag == nil, !draggingMark, draft == nil, !editingText,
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
        return CGPoint(x: clamped.x - selection.minX, y: clamped.y - selection.minY)
    }

    func setTool(_ newTool: MarkupTool) {
        guard resizeDrag == nil, !draggingMark, !choosesScrollRegion else { return }
        guard finishText(commit: true) else { return }
        closeFormatList()
        tool = newTool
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
    @objc private func rectangle() { setTool(.rectangle) }
    @objc private func cover() { setTool(.cover) }
    @objc private func text() { setTool(.text) }
    @objc private func number() { setTool(.number) }
    @objc private func toggleImageShadow() {
        guard phase == .editing, resizeDrag == nil, !draggingMark, finishText(commit: true) else { return }
        closeFormatList()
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
        guard !draggingMark, formatList == nil, let mark = selectedBounds else {
            deleteButton?.isHidden = true
            return
        }
        let global = mark.offsetBy(dx: selection.minX, dy: selection.minY)
        guard let panel = panels.first(where: { $0.frame.contains(CGPoint(x: global.midX, y: global.midY)) }),
              let canvas = panel.contentView else {
            deleteButton?.isHidden = true
            return
        }
        let control: CaptureHUDButton
        if let deleteButton { control = deleteButton }
        else {
            control = hudButton("删除标注 (Delete)", symbol: "xmark", action: #selector(deleteSelectedMark))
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
        closeFormatList()
        guard let change = changes.popLast() else { return }
        change.applying(to: &marks, forward: false)
        undone.append(change)
        selectedMark = nil
        message = nil
        refresh()
    }
    @objc func redo() {
        guard resizeDrag == nil, !draggingMark, finishText(commit: true) else { return }
        closeFormatList()
        guard let change = undone.popLast() else { return }
        change.applying(to: &marks, forward: true)
        changes.append(change)
        selectedMark = nil
        message = nil
        refresh()
    }
    @objc private func reselect() {
        guard phase == .editing, resizeDrag == nil, !draggingMark else { return }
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

    func escape() {
        if closeFormatList() { return }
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
        closeFormatList()
        do {
            let rendered = try CaptureRaster.render(image: image, size: selection.size, marks: marks)
            let scale = max(CGFloat(rendered.width) / selection.width, CGFloat(rendered.height) / selection.height)
            let result = imageShadow ? try CaptureImageShadow.adding(to: rendered, scale: scale) : rendered
            try deliver(result, selection.size, destination)
            finish(.success(()))
        } catch {
            // Retain the frozen region and marks so the user can choose another destination.
            message = destination == .file ? "保存失败，可改用复制。 " + error.localizedDescription : error.localizedDescription
            refresh()
        }
    }

    private func clearToolbar() {
        closeFormatList()
        toolbar?.removeFromSuperview()
        toolbar = nil
        toolButtons.removeAll()
        undoButton = nil
        redoButton = nil
        shadowButton = nil
        formatButton = nil
    }

    private var formatTitle: String {
        Self.fileFormats.first(where: { $0.0 == fileFormat })?.1 ?? "PNG"
    }

    @discardableResult
    private func closeFormatList() -> Bool {
        guard let formatList else { return false }
        formatList.removeFromSuperview()
        self.formatList = nil
        formatItems.removeAll()
        if let formatButton { styleSelection(formatButton, on: false) }
        refresh()
        return true
    }

    @objc private func selectFileFormat() {
        if closeFormatList() { return }
        guard finishText(commit: true) else { return }
        guard let button = formatButton, let canvas = button.window?.contentView else { return }
        let position = canvas.convert(button.bounds, from: button)
        let size = CGSize(width: 104, height: 96)
        let x = min(max(8, position.midX - size.width / 2), canvas.bounds.maxX - size.width - 8)
        let above = position.maxY + 10
        let y = above + size.height <= canvas.bounds.maxY - 8 ? above : max(8, position.minY - size.height - 10)
        let list = hud(frame: CGRect(origin: CGPoint(x: x, y: y), size: size))
        list.setAccessibilityLabel("截图文件格式")
        formatFocus = Self.fileFormats.firstIndex(where: { $0.0 == fileFormat }) ?? 0
        for (index, format) in Self.fileFormats.enumerated() {
            let item = hudButton(format.1, symbol: format.0 == fileFormat ? "checkmark" : nil,
                                 action: #selector(applyFileFormat(_:)), title: format.1)
            item.tag = index
            item.frame = CGRect(x: 4, y: 64 - CGFloat(index) * 28, width: 96, height: 28)
            list.addSubview(item)
            formatItems.append(item)
            styleSelection(item, on: index == formatFocus)
        }
        canvas.addSubview(list)
        formatList = list
        styleSelection(button, on: true)
        hoverCorner(nil)
        refresh()
    }

    @objc private func applyFileFormat(_ sender: NSButton) {
        guard Self.fileFormats.indices.contains(sender.tag) else { return }
        fileFormat = Self.fileFormats[sender.tag].0
        if let formatButton {
            formatButton.title = formatTitle
            formatButton.setAccessibilityValue(formatTitle)
            styleSelection(formatButton, on: false)
        }
        closeFormatList()
    }

    func handleFormatKey(_ key: UInt16) -> Bool {
        guard formatList != nil else { return false }
        switch key {
        case 53: closeFormatList()
        case 36, 76: applyFileFormat(formatItems[formatFocus])
        case 125, 126:
            formatFocus = (formatFocus + (key == 125 ? 1 : -1) + formatItems.count) % formatItems.count
            for (index, item) in formatItems.enumerated() { styleSelection(item, on: index == formatFocus) }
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

    private func hudButton(_ label: String, symbol: String?, action: Selector, title: String = "") -> CaptureHUDButton {
        let button = CaptureHUDButton(frame: .zero)
        button.title = title
        button.target = self
        button.action = action
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        if let symbol {
            let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                ?? (symbol == "shadow" ? NSImage(systemSymbolName: "square.on.square", accessibilityDescription: nil) : nil)
            button.image = glyph?.withSymbolConfiguration(configuration)
        }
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
        stack.orientation = .horizontal; stack.alignment = .centerY; stack.spacing = 3
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 7, bottom: 5, right: 7)
        func control(_ label: String, _ symbol: String?, _ selector: Selector, text: String = "", width: CGFloat = 27) -> CaptureHUDButton {
            let button = hudButton(label, symbol: symbol, action: selector, title: text)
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
            toolButtons[.arrow] = control("画箭头 (A)", "arrow.up.right", #selector(arrow))
            toolButtons[.rectangle] = control("画矩形框 (R)", "rectangle", #selector(rectangle))
            toolButtons[.cover] = control("实心遮盖 (B)", "rectangle.fill", #selector(cover))
            toolButtons[.text] = control("文字 (T)", "character.textbox", #selector(text))
            let number = control("步骤序号 (N)", nil, #selector(number))
            number.image = CaptureStepBadge.toolbarImage()
            toolButtons[.number] = number
            divider()
            let shadow = control("图片阴影", "shadow", #selector(toggleImageShadow))
            styleSelection(shadow, on: imageShadow)
            shadow.setAccessibilityValue(imageShadow ? "已开启" : "已关闭")
            shadowButton = shadow
            divider()
            undoButton = control("撤销上一次标注 (⌘Z)", "arrow.uturn.backward", #selector(undo))
            redoButton = control("重做上一次标注 (⇧⌘Z)", "arrow.uturn.forward", #selector(redo))
            divider()
        }
        _ = control("重新框选", "viewfinder", #selector(reselect))
        _ = control("取消 (Esc)", "xmark", #selector(cancelButton))
        if choosesScrollRegion {
            _ = control("开始长截图 (Return)", "rectangle.portrait.on.rectangle.portrait", #selector(copyButton), text: "开始长截图", width: 99)
        } else {
            divider()
            let format = control("保存格式", "chevron.down", #selector(selectFileFormat), text: formatTitle, width: 58)
            format.imagePosition = .imageTrailing
            format.setAccessibilityValue(formatTitle)
            formatButton = format
            _ = control("保存到设置的目录 (⌘S)", nil, #selector(saveButton), text: "保存", width: 38)
            let copy = control("复制到剪贴板 (Return)", nil, #selector(copyButton), text: "复制", width: 43)
            copy.fill = NSColor(srgbRed: 0.69, green: 0.92, blue: 0.85, alpha: 1)
            copy.attributedTitle = NSAttributedString(string: "复制", attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor(white: 0.09, alpha: 1)
            ])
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
        case "c": editor.complete(.clipboard)
        case "s": editor.complete(.file)
        case "z": editor.undo()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard let editor, !editor.editingText else { super.keyDown(with: event); return }
        if editor.handleFormatKey(event.keyCode) { return }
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
            if editor.imageShadow {
                ctx.saveGState()
                CaptureImageShadow.apply(to: ctx, scale: 1)
                ctx.setFillColor(CGColor(gray: 0, alpha: 1))
                ctx.fill(local)
                ctx.restoreGState()
            }
            ctx.saveGState()
            ctx.clip(to: local)
            if let image = editor.image { ctx.draw(image, in: editor.imageRegion.offsetBy(dx: -origin.x, dy: -origin.y)) }
            ctx.translateBy(x: local.minX, y: local.minY)
            let imageBounds = CGRect(origin: .zero, size: local.size)
            let dx = editor.imageRegion.minX - editor.selection.minX, dy = editor.imageRegion.minY - editor.selection.minY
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
            let size = "\(Int(pixels.width)) × \(Int(pixels.height)) px" + (editor.imageShadow ? " · 阴影" : "")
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
