import AppKit

@MainActor final class CaptureHUDButton: NSButton {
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

@MainActor final class RegionCanvas: NSView {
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
