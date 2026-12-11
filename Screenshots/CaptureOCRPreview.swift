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

@MainActor
final class CaptureOCRPreview: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var textView: NSTextView?
    private var countLabel: NSTextField?
    private var statusLabel: NSTextField?
    private var spinner: NSProgressIndicator?
    private var copyButton: NSButton?
    private var activeGeneration: UInt64?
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
        guard request.generation == currentGenerationProvider() else { return }
        ensurePanel(previousApp: previousApp, generation: request.generation)
        draftText = ""
        if NSApp.activationPolicy() == .prohibited {
            headlessOpen = true
            return
        }
        panel?.title = "识别结果 · 正在识别…"
        textView?.isEditable = false
        textView?.textColor = .secondaryLabelColor
        textView?.string = "正在本机识别选区文字，请稍候…"
        countLabel?.stringValue = "识别中"
        statusLabel?.stringValue = ""
        copyButton?.isEnabled = false
        spinner?.isHidden = false
        spinner?.startAnimation(nil)
        bringToFront(focusTextView: false)
    }

    func present(request: OCRRequest, lines: [CaptureTextLine], previousApp: NSRunningApplication? = nil) {
        guard request.generation == currentGenerationProvider() else { return }
        let initialText = CaptureTextRecognition.joinLines(lines)
        ensurePanel(previousApp: previousApp ?? self.previousApp, generation: request.generation)
        draftText = initialText

        if NSApp.activationPolicy() == .prohibited {
            headlessOpen = true
            return
        }

        spinner?.stopAnimation(nil)
        spinner?.isHidden = true
        panel?.title = "识别结果（可编辑）"
        textView?.isEditable = true
        textView?.textColor = .labelColor
        textView?.string = initialText
        countLabel?.stringValue = "\(initialText.count) 字 · \(lines.count) 行"
        statusLabel?.stringValue = ""
        copyButton?.isEnabled = !initialText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        bringToFront(focusTextView: true)
    }

    func presentFailure(request: OCRRequest, message: String, previousApp: NSRunningApplication? = nil) {
        guard request.generation == currentGenerationProvider() else { return }
        ensurePanel(previousApp: previousApp ?? self.previousApp, generation: request.generation)
        draftText = ""

        if NSApp.activationPolicy() == .prohibited {
            headlessOpen = true
            return
        }

        spinner?.stopAnimation(nil)
        spinner?.isHidden = true
        panel?.title = "识别结果"
        textView?.isEditable = false
        textView?.textColor = .secondaryLabelColor
        textView?.string = message
        countLabel?.stringValue = "0 字"
        statusLabel?.stringValue = "未能提取文字"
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

        let rect = NSRect(x: 0, y: 0, width: 480, height: 340)
        let panel = NSPanel(
            contentRect: rect,
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "识别结果（可编辑）"
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        panel.center()

        let root = NSView(frame: rect)
        root.autoresizingMask = [.width, .height]

        let scroll = NSScrollView(frame: NSRect(x: 16, y: 54, width: rect.width - 32, height: rect.height - 70))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let tv = NSTextView(frame: scroll.contentView.bounds)
        tv.autoresizingMask = [.width]
        tv.isEditable = true
        tv.isRichText = false
        tv.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        tv.textContainerInset = NSSize(width: 6, height: 8)
        tv.delegate = self
        scroll.documentView = tv
        root.addSubview(scroll)

        let spin = NSProgressIndicator(frame: NSRect(x: 16, y: 18, width: 16, height: 16))
        spin.style = .spinning
        spin.controlSize = .small
        spin.isHidden = true
        root.addSubview(spin)

        let count = NSTextField(labelWithString: "")
        count.frame = NSRect(x: 38, y: 17, width: 130, height: 18)
        count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        count.textColor = .secondaryLabelColor
        root.addSubview(count)

        let status = NSTextField(labelWithString: "")
        status.frame = NSRect(x: 170, y: 17, width: 130, height: 18)
        status.font = .systemFont(ofSize: 12)
        status.textColor = .systemOrange
        root.addSubview(status)

        let cancelBtn = NSButton(title: "关闭", target: self, action: #selector(handleCancel))
        cancelBtn.frame = NSRect(x: rect.width - 178, y: 12, width: 72, height: 30)
        cancelBtn.autoresizingMask = [.minXMargin, .maxYMargin]
        cancelBtn.keyEquivalent = "\u{1b}"
        root.addSubview(cancelBtn)

        let copyBtn = NSButton(title: "复制文字", target: self, action: #selector(handleCopy))
        copyBtn.frame = NSRect(x: rect.width - 100, y: 12, width: 84, height: 30)
        copyBtn.autoresizingMask = [.minXMargin, .maxYMargin]
        copyBtn.bezelStyle = .rounded
        copyBtn.keyEquivalent = "\r"
        copyBtn.isEnabled = false
        root.addSubview(copyBtn)

        panel.contentView = root
        self.panel = panel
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
        dismiss(restoreFocus: true)
    }

    @objc private func handleCopy() {
        _ = confirmCopy()
    }

    func windowWillClose(_ notification: Notification) {
        dismiss(restoreFocus: true)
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
