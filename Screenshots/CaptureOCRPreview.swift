import AppKit
import Foundation

enum CaptureOCRClipboard {
    @discardableResult
    static func copy(_ text: String, to board: NSPasteboard = .general) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        board.clearContents()
        return board.setString(text, forType: .string)
    }
}

private final class DynamicOCREditorBox: NSView {
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 1
    }

    required init?(coder: NSCoder) { nil }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

@MainActor
final class CaptureOCRPreview: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var headerTitle: NSTextField?
    private var headerSubtitle: NSTextField?
    private var textView: NSTextView?
    private var countLabel: NSTextField?
    private var statusLabel: NSTextField?
    private var spinner: NSProgressIndicator?
    private var copyButton: NSButton?
    private var retryButton: NSButton?
    var onRetry: (() -> Void)?
    private var activeGeneration: UInt64?
    private var dismissedGeneration: UInt64?
    var onUserCancel: (() -> Void)?
    var onStage: ((CaptureResult, String?) async throws -> Void)?
    var onFinished: (() -> Void)?
    private var source: CaptureResult?
    private weak var sourceView: NSImageView?
    private weak var editorBox: NSView?
    private weak var stageButton: NSButton?
    private weak var extraButton: NSPopUpButton?
    private var previewTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var hasText: Bool { !(textView?.string ?? draftText).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func attach(_ result: CaptureResult, near screen: NSScreen? = nil) {
        guard activeGeneration != nil else { return }
        source = result
        if let panel, let screen {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: max(frame.minX, frame.maxX - panel.frame.width - 16), y: frame.minY + 16))
        }
        layoutProof()
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            let thumb = try? await CaptureWorker.shared.run { try CaptureRaster.preview(result.image, maxSide: 620) }
            guard let self, let thumb, !Task.isCancelled, self.source?.revision == result.revision else { return }
            self.sourceView?.image = NSImage(cgImage: thumb, size: .zero)
        }
        updateActions()
    }

    private func layoutProof() {
        guard let frame = panel?.contentView?.bounds else { return }
        let body = NSRect(x: 18, y: 75, width: frame.width - 36, height: frame.height - 145)
        sourceView?.isHidden = source == nil
        if source == nil {
            editorBox?.frame = body
        } else if frame.width >= 620 {
            let first = floor((body.width - 12) * 0.45)
            sourceView?.frame = NSRect(x: body.minX, y: body.minY, width: first, height: body.height)
            editorBox?.frame = NSRect(x: body.minX + first + 12, y: body.minY, width: body.width - first - 12, height: body.height)
        } else {
            let height = floor(body.height * 0.38)
            sourceView?.frame = NSRect(x: body.minX, y: body.maxY - height, width: body.width, height: height)
            editorBox?.frame = NSRect(x: body.minX, y: body.minY, width: body.width, height: body.height - height - 10)
        }
    }

    func windowDidResize(_ notification: Notification) { layoutProof() }

    private func updateActions() {
        let enabled = hasText && exportTask == nil && (textView?.isEditable ?? true)
        copyButton?.isEnabled = enabled
        stageButton?.isEnabled = enabled && source != nil && onStage != nil
        extraButton?.isEnabled = enabled
    }
    private var loadingHint: Task<Void, Never>?
    private var draftText: String = ""
    private var headlessOpen = false
    private var previousApp: NSRunningApplication?
    private let pasteboardProvider: () -> NSPasteboard
    private let currentGenerationProvider: () -> UInt64

    var isOpen: Bool { panel?.isVisible == true || headlessOpen }

    init(
        pasteboardProvider: @escaping () -> NSPasteboard = { .general },
        currentGenerationProvider: @escaping () -> UInt64
    ) {
        self.pasteboardProvider = pasteboardProvider
        self.currentGenerationProvider = currentGenerationProvider
        super.init()
    }

    func presentLoading(request: OCRRequest, previousApp: NSRunningApplication? = nil) {
        guard request.generation == currentGenerationProvider(), request.generation != dismissedGeneration else { return }
        loadingHint?.cancel()
        ensurePanel(previousApp: previousApp, generation: request.generation)
        draftText = ""
        if NSApp.activationPolicy() == .prohibited {
            headlessOpen = true
            return
        }
        headerTitle?.stringValue = "屏幕 OCR"
        headerSubtitle?.stringValue = "正在本机识别选区文字…"
        textView?.isEditable = false
        textView?.textColor = .secondaryLabelColor
        textView?.string = "正在识别文字，请稍候…"
        countLabel?.stringValue = "识别中"
        statusLabel?.stringValue = ""
        copyButton?.isEnabled = false
        spinner?.isHidden = false
        spinner?.startAnimation(nil)
        loadingHint = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(1))
                self?.headerSubtitle?.stringValue = "仍在本机识别，可按 Esc 取消"
                try await Task.sleep(for: .seconds(4))
                self?.headerSubtitle?.stringValue = "这次识别较慢，取消后可以重新框选"
                self?.retryButton?.isHidden = false
            } catch {}
        }
        bringToFront(focusTextView: false)
    }

    func present(request: OCRRequest, lines: [CaptureTextLine], previousApp: NSRunningApplication? = nil) {
        guard request.generation == currentGenerationProvider(), request.generation != dismissedGeneration else { return }
        loadingHint?.cancel()
        let initialText = CaptureTextRecognition.joinLines(lines)
        ensurePanel(previousApp: previousApp ?? self.previousApp, generation: request.generation)
        draftText = initialText

        if NSApp.activationPolicy() == .prohibited {
            headlessOpen = true
            return
        }

        spinner?.stopAnimation(nil)
        spinner?.isHidden = true
        retryButton?.isHidden = true
        headerTitle?.stringValue = "识别结果"
        headerSubtitle?.stringValue = "可直接编辑，按 ↩ 复制并返回原应用"
        textView?.isEditable = true
        textView?.textColor = .labelColor
        textView?.string = initialText
        countLabel?.stringValue = "\(initialText.count) 字 · \(lines.count) 行"
        statusLabel?.stringValue = ""
        updateActions()
        if panel?.isKeyWindow == true, let textView { panel?.makeFirstResponder(textView) }
    }

    func presentFailure(request: OCRRequest, message: String, previousApp: NSRunningApplication? = nil) {
        guard request.generation == currentGenerationProvider(), request.generation != dismissedGeneration else { return }
        loadingHint?.cancel()
        ensurePanel(previousApp: previousApp ?? self.previousApp, generation: request.generation)
        draftText = ""

        if NSApp.activationPolicy() == .prohibited {
            headlessOpen = true
            return
        }

        spinner?.stopAnimation(nil)
        spinner?.isHidden = true
        retryButton?.isHidden = false
        headerTitle?.stringValue = "未识别到文字"
        headerSubtitle?.stringValue = "可重新框选更清晰的区域"
        textView?.isEditable = false
        textView?.textColor = .secondaryLabelColor
        textView?.string = message
        countLabel?.stringValue = "0 字"
        statusLabel?.stringValue = ""
        copyButton?.isEnabled = false
        updateActions()
    }

    private func ensurePanel(previousApp: NSRunningApplication?, generation: UInt64) {
        self.activeGeneration = generation
        if let previousApp { self.previousApp = previousApp }

        if NSApp.activationPolicy() == .prohibited {
            self.headlessOpen = true
            return
        }

        if panel != nil { return }

        let rect = NSRect(x: 0, y: 0, width: 690, height: 402)
        let panel = NSPanel(
            contentRect: rect,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "屏幕 OCR"
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.minSize = NSSize(width: 458, height: 340)
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        panel.center()

        let root = NSVisualEffectView(frame: rect)
        root.material = .windowBackground
        root.blendingMode = .behindWindow
        root.state = .active
        root.autoresizingMask = [.width, .height]

        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            root.state = .inactive
            root.wantsLayer = true
            root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
        let picture = NSImageView()
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.setAccessibilityLabel("本次识别的成品截图")
        picture.wantsLayer = true
        picture.layer?.cornerRadius = 11
        picture.layer?.masksToBounds = true
        picture.layer?.backgroundColor = NSColor.secondaryLabelColor.withAlphaComponent(0.08).cgColor
        root.addSubview(picture)
        sourceView = picture

        // Header bar
        let iconBadge = NSView(frame: NSRect(x: 18, y: rect.height - 54, width: 32, height: 32))
        iconBadge.wantsLayer = true
        iconBadge.layer?.cornerRadius = 9
        iconBadge.layer?.backgroundColor = NSColor(calibratedRed: 0.49, green: 0.36, blue: 0.93, alpha: 0.90).cgColor
        iconBadge.autoresizingMask = [.minYMargin]
        let glyph = NSImageView(frame: NSRect(x: 7, y: 7, width: 18, height: 18))
        glyph.image = NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: nil)
        glyph.contentTintColor = .white
        iconBadge.addSubview(glyph)
        root.addSubview(iconBadge)

        let titleField = NSTextField(labelWithString: "识别结果")
        titleField.frame = NSRect(x: 60, y: rect.height - 39, width: 260, height: 19)
        titleField.font = .systemFont(ofSize: 14, weight: .semibold)
        titleField.autoresizingMask = [.minYMargin, .width]
        root.addSubview(titleField)

        let subtitleField = NSTextField(labelWithString: "可直接编辑，按 ↩ 复制并返回原应用")
        subtitleField.frame = NSRect(x: 60, y: rect.height - 55, width: rect.width - 186, height: 16)
        subtitleField.font = .systemFont(ofSize: 11.5)
        subtitleField.textColor = .secondaryLabelColor
        subtitleField.autoresizingMask = [.minYMargin, .width]
        root.addSubview(subtitleField)

        // Rounded text container (dynamically resolves light/dark colors on appearance change)
        let editorBox = DynamicOCREditorBox(frame: NSRect(x: 18, y: 58, width: rect.width - 36, height: rect.height - 124))
        editorBox.autoresizingMask = [.width, .height]

        let scroll = NSScrollView(frame: editorBox.bounds.insetBy(dx: 4, dy: 4))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let tv = NSTextView(frame: scroll.contentView.bounds)
        tv.autoresizingMask = [.width]
        tv.isEditable = true
        tv.isRichText = false
        tv.drawsBackground = false
        tv.textColor = .labelColor
        tv.insertionPointColor = .labelColor
        tv.font = .systemFont(ofSize: 13.5, weight: .regular)
        tv.textContainerInset = NSSize(width: 8, height: 10)
        tv.delegate = self
        scroll.documentView = tv
        editorBox.addSubview(scroll)
        root.addSubview(editorBox)
        self.editorBox = editorBox

        let retry = NSButton(title: "重新框选", target: self, action: #selector(retryClick))
        retry.frame = NSRect(x: rect.width - 117, y: rect.height - 50, width: 98, height: 28)
        retry.autoresizingMask = [.minXMargin, .minYMargin]
        retry.isHidden = true
        retryButton = retry
        root.addSubview(retry)

        // Footer bar
        let spin = NSProgressIndicator(frame: NSRect(x: 18, y: 51, width: 16, height: 16))
        spin.style = .spinning
        spin.controlSize = .small
        spin.isHidden = true
        spin.autoresizingMask = [.maxYMargin]
        root.addSubview(spin)

        let count = NSTextField(labelWithString: "")
        count.frame = NSRect(x: 40, y: 51, width: 118, height: 18)
        count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        count.textColor = .secondaryLabelColor
        count.autoresizingMask = [.maxYMargin]
        root.addSubview(count)

        let status = NSTextField(labelWithString: "")
        status.frame = NSRect(x: 155, y: 51, width: rect.width - 174, height: 18)
        status.font = .systemFont(ofSize: 12)
        status.textColor = .systemOrange
        status.autoresizingMask = [.maxYMargin, .width]
        root.addSubview(status)

        let cancelBtn = NSButton(title: "关闭", target: self, action: #selector(handleCancel))
        cancelBtn.frame = NSRect(x: rect.width - 308, y: 13, width: 70, height: 30)
        cancelBtn.bezelStyle = .rounded
        cancelBtn.autoresizingMask = [.minXMargin, .maxYMargin]
        cancelBtn.keyEquivalent = "\u{1b}"
        root.addSubview(cancelBtn)

        let copyBtn = NSButton(title: "复制文字", target: self, action: #selector(handleCopy))
        copyBtn.frame = NSRect(x: rect.width - 234, y: 13, width: 90, height: 30)
        copyBtn.autoresizingMask = [.minXMargin, .maxYMargin]
        copyBtn.bezelStyle = .rounded
        copyBtn.contentTintColor = nil
        copyBtn.keyEquivalent = "\r"
        copyBtn.isEnabled = false
        root.addSubview(copyBtn)

        let stage = NSButton(title: "图文一起入架", target: self, action: #selector(stageBoth))
        stage.frame = NSRect(x: rect.width - 139, y: 13, width: 123, height: 30)
        stage.bezelStyle = .rounded
        stage.autoresizingMask = [.minXMargin, .maxYMargin]
        stage.keyEquivalent = "\r"
        stage.keyEquivalentModifierMask = [.command]
        stage.isEnabled = false
        stage.toolTip = "将成品和校对后的文字作为两个文件放入暂存架（⌘↩）"
        root.addSubview(stage)
        stageButton = stage

        let extra = NSPopUpButton(frame: NSRect(x: 14, y: 14, width: 100, height: 28), pullsDown: true)
        extra.addItem(withTitle: "更多操作")
        for (title, action) in [("复制图文", #selector(copyPair)), ("复制为 Markdown", #selector(copyMarkdown))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            extra.menu?.addItem(item)
        }
        extra.isEnabled = false
        extra.autoresizingMask = [.maxYMargin]
        root.addSubview(extra)
        extraButton = extra

        panel.contentView = root
        self.panel = panel
        self.headerTitle = titleField
        self.headerSubtitle = subtitleField
        self.textView = tv
        self.countLabel = count
        self.statusLabel = status
        self.spinner = spin
        self.copyButton = copyBtn
        layoutProof()
        NotificationCenter.default.addObserver(self, selector: #selector(resigned), name: NSApplication.didResignActiveNotification, object: nil)
    }

    private func bringToFront(focusTextView: Bool) {
        guard NSApp.activationPolicy() != .prohibited, let panel else { return }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        if focusTextView, let textView {
            panel.makeFirstResponder(textView)
        }
    }

    @discardableResult
    func confirmCopy() -> Bool {
        guard exportTask == nil, let gen = activeGeneration, gen == currentGenerationProvider(), textView?.isEditable ?? true else { return false }
        let text = textView?.string ?? draftText
        let ok = CaptureOCRClipboard.copy(text, to: pasteboardProvider())
        if ok {
            dismiss(restoreFocus: true)
            onFinished?()
            return true
        } else {
            statusLabel?.stringValue = "复制失败，请重试"
            return false
        }
    }

    @objc private func resigned() {
        guard activeGeneration != nil else { return }
        dismiss(restoreFocus: false)
        onUserCancel?()
    }

    @objc private func copyMarkdown() {
        guard let generation = activeGeneration, generation == currentGenerationProvider(), hasText else { return }
        let text = textView?.string ?? draftText
        let longest = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
        let fence = String(repeating: "`", count: max(3, longest + 1))
        if CaptureOCRClipboard.copy("## 复现材料\n\n\(fence)text\n\(text)\n\(fence)", to: pasteboardProvider()) {
            dismiss(restoreFocus: true)
            onFinished?()
        } else { statusLabel?.stringValue = "复制失败，请重试" }
    }

    @objc private func stageBoth() { exportPair(stage: true) }
    @objc private func copyPair() { exportPair(stage: false) }

    func exportPair(stage: Bool) {
        guard exportTask == nil, let source, let generation = activeGeneration,
              generation == currentGenerationProvider(), hasText else { return }
        let text = textView?.string ?? draftText
        statusLabel?.stringValue = stage ? "正在准备两个文件…" : "正在准备图文…"
        textView?.isEditable = false
        exportTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                if stage {
                    guard let onStage else { throw CancellationError() }
                    try await onStage(source, text)
                } else {
                    let board = self.pasteboardProvider()
                    let stamp = board.changeCount
                    let png = try await CaptureWorker.shared.run {
                        try source.encodedPNG ?? CaptureRaster.encode(source.image, format: "png")
                    }
                    guard !Task.isCancelled, board.changeCount == stamp,
                          self.activeGeneration == generation, self.currentGenerationProvider() == generation else {
                        throw CancellationError()
                    }
                    try CaptureTransfer.writePNG(png, to: board, text: text)
                }
                guard self.activeGeneration == generation, !Task.isCancelled else { return }
                self.dismiss(restoreFocus: true)
                self.onFinished?()
            } catch {
                guard self.activeGeneration == generation, !Task.isCancelled else { return }
                self.statusLabel?.stringValue = error is CancellationError ? "剪贴板已变化，请重试。" : error.localizedDescription
                self.statusLabel?.toolTip = self.statusLabel?.stringValue
                self.textView?.isEditable = true
                self.exportTask = nil
                self.updateActions()
            }
        }
        updateActions()
    }

    func dismiss(restoreFocus: Bool) {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didResignActiveNotification, object: nil)
        previewTask?.cancel()
        previewTask = nil
        exportTask?.cancel()
        exportTask = nil
        source = nil
        loadingHint?.cancel()
        loadingHint = nil
        retryButton = nil
        if let activeGeneration { dismissedGeneration = activeGeneration }
        let targetApp = previousApp
        previousApp = nil
        activeGeneration = nil
        draftText = ""
        headlessOpen = false
        spinner?.stopAnimation(nil)
        let closingPanel = panel
        panel = nil
        closingPanel?.delegate = nil
        closingPanel?.orderOut(nil)
        closingPanel?.close()
        headerTitle = nil
        headerSubtitle = nil
        textView = nil
        countLabel = nil
        statusLabel = nil
        spinner = nil
        copyButton = nil
        if restoreFocus, let targetApp,
           targetApp.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           NSApp.isActive {
            targetApp.activate()
        }
    }

    @objc private func handleCancel() {
        guard activeGeneration != nil else { return }
        dismiss(restoreFocus: true)
        onUserCancel?()
    }

    @objc private func retryClick() {
        handleCancel()
        onRetry?()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard activeGeneration != nil, exportTask == nil else { return }
        dismiss(restoreFocus: false)
        onUserCancel?()
    }

    @objc private func handleCopy() {
        _ = confirmCopy()
    }

    func windowWillClose(_ notification: Notification) {
        handleCancel()
    }
}

extension CaptureOCRPreview: NSTextViewDelegate {
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if selector == #selector(NSResponder.cancelOperation(_:)) { handleCancel(); return true }
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        let modifiers = NSApp.currentEvent?.modifierFlags ?? []
        if modifiers.contains(.shift) { return false }
        if modifiers.contains(.command) { stageBoth() }
        else if modifiers.contains(.option) { copyPair() }
        else { _ = confirmCopy() }
        return true
    }

    func textDidChange(_ notification: Notification) {
        let text = textView?.string ?? ""
        draftText = text
        countLabel?.stringValue = "\(text.count) 字"
        updateActions()
        statusLabel?.stringValue = ""
    }
}
