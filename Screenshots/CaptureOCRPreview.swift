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
    private var copyButton: NSButton?
    private var activeGeneration: UInt64?
    private var draftText: String = ""
    private var headlessOpen = false
    private var previousApp: NSRunningApplication?
    private let pasteboardProvider: () -> NSPasteboard
    private let currentGenerationProvider: () -> UInt64
    private var resignObserver: NSObjectProtocol?

    var isOpen: Bool { panel?.isVisible == true || headlessOpen }

    init(
        pasteboardProvider: @escaping () -> NSPasteboard = { .general },
        currentGenerationProvider: @escaping () -> UInt64
    ) {
        self.pasteboardProvider = pasteboardProvider
        self.currentGenerationProvider = currentGenerationProvider
        super.init()
    }

    func present(request: OCRRequest, lines: [CaptureTextLine], previousApp: NSRunningApplication? = nil) {
        dismiss(restoreFocus: false)
        guard request.generation == currentGenerationProvider() else { return }
        let initialText = CaptureTextRecognition.joinLines(lines)
        self.activeGeneration = request.generation
        self.draftText = initialText
        self.previousApp = previousApp

        if NSApp.activationPolicy() == .prohibited {
            self.headlessOpen = true
            return
        }

        let rect = NSRect(x: 0, y: 0, width: 460, height: 320)
        let panel = NSPanel(
            contentRect: rect,
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "识别结果（可编辑）"
        panel.level = .floating
        panel.isReleasedWhenClosed = false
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
        tv.string = initialText
        tv.delegate = self
        scroll.documentView = tv
        root.addSubview(scroll)

        let count = NSTextField(labelWithString: "\(initialText.count) 字")
        count.frame = NSRect(x: 16, y: 18, width: 120, height: 20)
        count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        count.textColor = .secondaryLabelColor
        root.addSubview(count)

        let status = NSTextField(labelWithString: "")
        status.frame = NSRect(x: 136, y: 18, width: 140, height: 20)
        status.font = .systemFont(ofSize: 12)
        status.textColor = .systemOrange
        root.addSubview(status)

        let cancelBtn = NSButton(title: "取消", target: self, action: #selector(handleCancel))
        cancelBtn.frame = NSRect(x: rect.width - 178, y: 12, width: 72, height: 30)
        cancelBtn.autoresizingMask = [.minXMargin, .maxYMargin]
        cancelBtn.keyEquivalent = "\u{1b}"
        root.addSubview(cancelBtn)

        let copyBtn = NSButton(title: "复制文字", target: self, action: #selector(handleCopy))
        copyBtn.frame = NSRect(x: rect.width - 100, y: 12, width: 84, height: 30)
        copyBtn.autoresizingMask = [.minXMargin, .maxYMargin]
        copyBtn.bezelStyle = .rounded
        copyBtn.keyEquivalent = "\r"
        copyBtn.isEnabled = !initialText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        root.addSubview(copyBtn)

        panel.contentView = root
        self.panel = panel
        self.textView = tv
        self.countLabel = count
        self.statusLabel = status
        self.copyButton = copyBtn

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.dismiss(restoreFocus: false)
            }
        }

        if NSApp.activationPolicy() != .prohibited {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(tv)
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
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
        let targetApp = previousApp
        previousApp = nil
        activeGeneration = nil
        draftText = ""
        headlessOpen = false
        let closingPanel = panel
        panel = nil
        closingPanel?.delegate = nil
        closingPanel?.orderOut(nil)
        closingPanel?.close()
        textView = nil
        countLabel = nil
        statusLabel = nil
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
        countLabel?.stringValue = "\(text.count) 字"
        copyButton?.isEnabled = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        statusLabel?.stringValue = ""
    }
}
