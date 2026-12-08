import AppKit
import SwiftUI

struct SelectionPracticeView: View {
    private let board: NSPasteboard
    @State private var source = "春风吹过湖面，留下一圈圈涟漪。"
    @State private var destination = ""
    @State private var copied: String?
    @AppStorage("selection.direction") private var direction = "any"

    init(board: NSPasteboard = .general) { self.board = board }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("划词试用").font(.headline)
                Text("划选几个字，点浮层复制").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if !destination.isEmpty {
                    Button("清空", action: { destination = "" })
                        .buttonStyle(.borderless).controlSize(.small)
                        .accessibilityLabel("清空粘贴结果")
                }
            }
            VStack(spacing: 0) {
                row(.source, text: $source, placeholder: "输入一段文字后划选")
                Divider().padding(.horizontal, 10)
                row(.destination, text: $destination, placeholder: "点此按 ⌘V 粘贴")
            }
            .background(Color(nsColor: .textBackgroundColor).opacity(0.64), in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.12)) }
        }
    }

    private func row(_ field: PracticeField, text: Binding<String>, placeholder: String) -> some View {
        HStack(spacing: 8) {
            Text(field == .source ? "示例" : "粘贴")
                .font(.caption.weight(.medium)).foregroundStyle(.secondary).fixedSize()
            ZStack(alignment: .leading) {
                PracticeEditor(field: field, text: text, board: board, direction: direction,
                               onCopied: { copied = $0 })
                if text.wrappedValue.isEmpty {
                    Text(placeholder).font(.system(size: 13)).foregroundStyle(.secondary)
                        .padding(.leading, 4).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            if field == .destination, !destination.isEmpty, destination == copied {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    .help("与刚复制的文字一致").accessibilityLabel("与刚复制的文字一致")
            }
        }
        .padding(.horizontal, 10).frame(height: 33)
    }
}

private enum PracticeField { case source, destination }

private final class PracticeTextView: NSTextView {
    var presenter: SelectionPracticePresenter?
    var direction = "any"
    private(set) var selectingWithMouse = false

    override func mouseDown(with event: NSEvent) {
        guard let presenter else { super.mouseDown(with: event); return }
        presenter.dismiss()
        selectingWithMouse = true
        super.mouseDown(with: event)
        selectingWithMouse = false
        guard let window, window.firstResponder === self, selectedRange().length > 0 else { return }
        let start = window.convertPoint(toScreen: event.locationInWindow)
        let end: NSPoint
        if let release = NSApp.currentEvent, release.type == .leftMouseUp, release.window === window {
            end = window.convertPoint(toScreen: release.locationInWindow)
        } else {
            end = NSEvent.mouseLocation
        }
        if direction == "right", end.x - start.x < 3 { return }
        if direction == "left", start.x - end.x < 3 { return }
        presenter.present(in: self, near: end)
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { presenter?.dismiss() }
        return resigned
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { presenter?.dismiss() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func insertTab(_ sender: Any?) { window?.selectNextKeyView(self) }
    override func insertBacktab(_ sender: Any?) { window?.selectPreviousKeyView(self) }
}

private struct PracticeEditor: NSViewRepresentable {
    let field: PracticeField
    @Binding var text: String
    let board: NSPasteboard
    let direction: String
    let onCopied: (String) -> Void

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(_ text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            text.wrappedValue = editor.string
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let editor = notification.object as? PracticeTextView, let presenter = editor.presenter,
                  !editor.selectingWithMouse else { return }
            if editor.window?.firstResponder === editor, editor.direction == "any", editor.selectedRange().length > 0 {
                presenter.present(in: editor, near: nil)
            } else {
                presenter.dismiss()
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true

        let editor = PracticeTextView(frame: .zero)
        editor.identifier = .init(field == .source ? "selection.practice.source" : "selection.practice.destination")
        editor.setAccessibilityLabel(field == .source ? "划选示例文字" : "粘贴结果")
        editor.isEditable = true
        editor.isSelectable = true
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.drawsBackground = false
        editor.font = .systemFont(ofSize: 13)
        editor.textColor = .labelColor
        editor.textContainerInset = NSSize(width: 4, height: 8)
        editor.textContainer?.lineFragmentPadding = 0
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        editor.minSize = NSSize(width: 0, height: 33)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.string = text
        if field == .source {
            editor.presenter = SelectionPracticePresenter(board: board)
            editor.presenter?.onCopied = onCopied
        }
        editor.direction = direction
        editor.delegate = context.coordinator
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? PracticeTextView else { return }
        context.coordinator.text = $text
        editor.direction = direction
        editor.presenter?.onCopied = onCopied
        if editor.string != text { editor.string = text }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        if let editor = scroll.documentView as? PracticeTextView {
            editor.presenter?.dismiss()
            editor.delegate = nil
        }
    }
}
