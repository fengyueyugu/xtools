import AppKit

@MainActor final class CapturePinView: NSView {
    private struct Resize {
        let frame: CGRect
        let pointer: CGPoint
        let corner: CaptureGeometry.Corner
    }

    private static let inset: CGFloat = 4
    private static let minimumSize = CGSize(width: 104, height: 48)
    private var image: NSImage
    private let editImage: () -> Void
    private let copyImage: () -> Bool
    private let controls = NSView()
    private let editButton = PinButton()
    private let copyButton = PinButton()
    private let closeButton = PinButton()
    var requestClose: (() -> Void)?
    private var pointerTracking: NSTrackingArea?
    private var resize: Resize?
    private var feedback: Task<Void, Never>?

    static func frameSize(for image: CGSize) -> CGSize {
        CGSize(width: max(minimumSize.width, image.width + inset * 2),
               height: max(minimumSize.height, image.height + inset * 2))
    }

    init(frame: CGRect, image: CGImage, edit: @escaping () -> Void, copy: @escaping () -> Bool) {
        self.image = NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
        self.editImage = edit
        self.copyImage = copy
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        controls.appearance = NSAppearance(named: .darkAqua)
        controls.wantsLayer = true
        controls.layer?.backgroundColor = NSColor(white: 0.11, alpha: 0.95).cgColor
        controls.layer?.cornerRadius = 8
        controls.layer?.borderColor = NSColor.white.withAlphaComponent(0.20).cgColor
        controls.layer?.borderWidth = 1
        controls.isHidden = true
        configure(editButton, glyph: .pencil, title: "编辑钉图", action: #selector(editAction))
        configure(copyButton, glyph: .copy, title: "复制钉图", action: #selector(copyAction))
        configure(closeButton, glyph: .close, title: "关闭钉图", action: #selector(closeAction))
        controls.addSubview(editButton)
        controls.addSubview(copyButton)
        controls.addSubview(closeButton)
        addSubview(controls)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("钉住的截图")
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "编辑钉图", handler: { [weak self] in
                guard let self else { return false }
                self.editAction()
                return true
            }),
            NSAccessibilityCustomAction(name: "复制钉图", handler: { [weak self] in self?.copyAction() ?? false }),
            NSAccessibilityCustomAction(name: "关闭钉图", handler: { [weak self] in
                guard let self else { return false }
                self.closeAction()
                return true
            })
        ])
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func configure(_ button: NSButton, glyph: CaptureGlyph, title: String, action: Selector) {
        button.image = glyph.image()
        button.target = self
        button.action = action
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.contentTintColor = .white
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.refusesFirstResponder = true
    }

    override func layout() {
        super.layout()
        controls.frame = CGRect(x: bounds.maxX - 93, y: bounds.maxY - 35, width: 84, height: 26)
        editButton.frame = CGRect(x: 3, y: 2, width: 26, height: 22)
        copyButton.frame = CGRect(x: 29, y: 2, width: 26, height: 22)
        closeButton.frame = CGRect(x: 55, y: 2, width: 26, height: 22)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking { removeTrackingArea(pointerTracking) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate,
                                            .activeAlways, .inVisibleRect, .enabledDuringMouseDrag],
                                  owner: self)
        pointerTracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { updatePointer(event) }
    override func mouseMoved(with event: NSEvent) { updatePointer(event) }
    override func cursorUpdate(with event: NSEvent) { updatePointer(event) }
    override func mouseExited(with event: NSEvent) {
        if resize == nil { showControls(false) }
    }

    private func showControls(_ visible: Bool) {
        guard controls.isHidden == visible else { return }
        controls.isHidden = !visible
        needsDisplay = true
    }

    private func updatePointer(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        showControls(bounds.contains(point) || resize != nil)
        if let corner = resize?.corner ?? resizeCorner(at: point) { corner.cursor.set() }
        else if controls.frame.contains(point) { NSCursor.arrow.set() }
        else { NSCursor.openHand.set() }
    }

    private func resizeCorner(at point: CGPoint) -> CaptureGeometry.Corner? {
        guard point.y >= 0, point.y < 20, bounds.contains(point) else { return nil }
        if point.x < 20 { return .bottomLeft }
        return point.x >= bounds.maxX - 20 ? .bottomRight : nil
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let point = convert(event.locationInWindow, from: nil)
        if let corner = resizeCorner(at: point) {
            resize = Resize(frame: window.frame, pointer: window.convertPoint(toScreen: event.locationInWindow), corner: corner)
            corner.cursor.set()
        } else if event.clickCount > 1 { editAction() }
        else { window.performDrag(with: event) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let resize, let visible = window.screen?.visibleFrame else { return }
        let p = window.convertPoint(toScreen: event.locationInWindow)
        let original = resize.frame
        let width = original.width, height = original.height
        let dx = resize.corner.isLeft ? resize.pointer.x - p.x : p.x - resize.pointer.x
        let dy = resize.pointer.y - p.y
        let factor = 1 + (dx * width + dy * height) / (width * width + height * height)
        let room = resize.corner.isLeft ? original.maxX - visible.minX : visible.maxX - original.minX
        let maximum = min(room / width, (original.maxY - visible.minY) / height)
        let minimum = min(maximum, max(Self.minimumSize.width / width, Self.minimumSize.height / height))
        let scale = min(maximum, max(minimum, factor))
        guard scale > 0 else { return }
        let left = resize.corner.isLeft ? original.maxX - width * scale : original.minX
        window.setFrame(CGRect(x: left, y: original.maxY - height * scale,
                               width: width * scale, height: height * scale), display: true)
    }

    override func mouseUp(with event: NSEvent) {
        resize = nil
        updatePointer(event)
    }

    @objc @discardableResult private func copyAction() -> Bool {
        guard copyImage() else { return false }
        feedback?.cancel()
        copyButton.image = CaptureGlyph.check.image()
        copyButton.contentTintColor = .systemMint
        feedback = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            self.copyButton.image = CaptureGlyph.copy.image()
            self.copyButton.contentTintColor = .white
        }
        return true
    }

    @objc private func closeAction() {
        if let requestClose { requestClose() } else { window?.close() }
    }
    @objc private func editAction() { editImage() }

    func updateImage(_ source: CGImage) {
        image = NSImage(cgImage: source, size: CGSize(width: source.width, height: source.height))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: CGRect) {
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        NSColor(white: 0.16, alpha: 1).setFill()
        outline.fill()
        NSColor.white.withAlphaComponent(0.20).setStroke()
        outline.lineWidth = 1
        outline.stroke()

        let slot = bounds.insetBy(dx: Self.inset, dy: Self.inset)
        let device = min(slot.width / image.size.width, slot.height / image.size.height)
        let size = CGSize(width: image.size.width * device, height: image.size.height * device)
        let placement = CGRect(x: slot.midX - size.width / 2, y: slot.midY - size.height / 2,
                               width: size.width, height: size.height)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: placement, xRadius: 8, yRadius: 8).addClip()
        image.draw(in: placement, from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()

        if !controls.isHidden {
            let grip = NSBezierPath()
            grip.move(to: CGPoint(x: 15, y: 5))
            grip.line(to: CGPoint(x: 5, y: 15))
            grip.move(to: CGPoint(x: bounds.maxX - 15, y: 5))
            grip.line(to: CGPoint(x: bounds.maxX - 5, y: 15))
            grip.lineCapStyle = .round
            NSColor.black.withAlphaComponent(0.60).setStroke()
            grip.lineWidth = 3
            grip.stroke()
            NSColor.white.setStroke()
            grip.lineWidth = 1
            grip.stroke()
        }
    }
}

@MainActor private final class PinButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
