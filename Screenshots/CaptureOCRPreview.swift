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
        copyButton?.isEnabled = !initialText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        bringToFront(focusTextView: true)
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
        bringToFront(focusTextView: false)
    }

    private func ensurePanel(previousApp: NSRunningApplication?, generation: UInt64) {
        self.activeGeneration = generation
        if let previousApp { self.previousApp = previousApp }

        if NSApp.activationPolicy() == .prohibited {
            self.headlessOpen = true
            return
        }

        if panel != nil { return }

        let rect = NSRect(x: 0, y: 0, width: 500, height: 360)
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
        panel.minSize = NSSize(width: 380, height: 240)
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
        subtitleField.frame = NSRect(x: 60, y: rect.height - 55, width: 360, height: 15)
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

        let retry = NSButton(title: "重新框选", target: self, action: #selector(retryClick))
        retry.frame = NSRect(x: rect.width - 117, y: rect.height - 50, width: 98, height: 28)
        retry.autoresizingMask = [.minXMargin, .minYMargin]
        retry.isHidden = true
        retryButton = retry
        root.addSubview(retry)

        // Footer bar
        let spin = NSProgressIndicator(frame: NSRect(x: 18, y: 20, width: 16, height: 16))
        spin.style = .spinning
        spin.controlSize = .small
        spin.isHidden = true
        spin.autoresizingMask = [.maxYMargin]
        root.addSubview(spin)

        let count = NSTextField(labelWithString: "")
        count.frame = NSRect(x: 40, y: 19, width: 140, height: 18)
        count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        count.textColor = .secondaryLabelColor
        count.autoresizingMask = [.maxYMargin]
        root.addSubview(count)

        let status = NSTextField(labelWithString: "")
        status.frame = NSRect(x: 180, y: 19, width: 120, height: 18)
        status.font = .systemFont(ofSize: 12)
        status.textColor = .systemOrange
        status.autoresizingMask = [.maxYMargin]
        root.addSubview(status)

        let cancelBtn = NSButton(title: "关闭", target: self, action: #selector(handleCancel))
        cancelBtn.frame = NSRect(x: rect.width - 186, y: 13, width: 70, height: 30)
        cancelBtn.bezelStyle = .rounded
        cancelBtn.autoresizingMask = [.minXMargin, .maxYMargin]
        cancelBtn.keyEquivalent = "\u{1b}"
        root.addSubview(cancelBtn)

        let copyBtn = NSButton(title: "复制文字", target: self, action: #selector(handleCopy))
        copyBtn.frame = NSRect(x: rect.width - 108, y: 13, width: 90, height: 30)
        copyBtn.autoresizingMask = [.minXMargin, .maxYMargin]
        copyBtn.bezelStyle = .rounded
        copyBtn.contentTintColor = nil
        copyBtn.keyEquivalent = "\r"
        copyBtn.isEnabled = false
        root.addSubview(copyBtn)

        panel.contentView = root
        self.panel = panel
        self.headerTitle = titleField
        self.headerSubtitle = subtitleField
        self.textView = tv
        self.countLabel = count
        self.statusLabel = status
        self.spinner = spin
        self.copyButton = copyBtn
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
        guard let gen = activeGeneration, gen == currentGenerationProvider() else { return false }
        let text = textView?.string ?? draftText
        let ok = CaptureOCRClipboard.copy(text, to: pasteboardProvider())
        if ok {
            dismiss(restoreFocus: true)
            return true
        } else {
            statusLabel?.stringValue = "复制失败，请重试"
            return false
        }
    }

    func dismiss(restoreFocus: Bool) {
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
        guard activeGeneration != nil, !NSApp.isActive else { return }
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
    func textDidChange(_ notification: Notification) {
        let text = textView?.string ?? ""
        draftText = text
        countLabel?.stringValue = "\(text.count) 字"
        copyButton?.isEnabled = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        statusLabel?.stringValue = ""
    }
}
