import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ShortRecordingPanel: NSObject, NSWindowDelegate {
    let controller: ShortRecordingController
    private var panel: NSPanel?

    init(controller: ShortRecordingController) {
        self.controller = controller
        super.init()
    }

    func show() {
        if panel == nil {
            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 380, height: 220),
                styleMask: [.titled, .closable, .utilityWindow],
                backing: .buffered,
                defer: false
            )
            p.title = "问题复现短录屏"
            p.level = .floating
            p.isReleasedWhenClosed = false
            p.delegate = self
            p.center()
            p.contentView = NSHostingView(rootView: ShortRecordingPanelView(controller: controller) { [weak self] in
                self?.close()
            })
            panel = p
        }
        if NSApp.activationPolicy() != .prohibited {
            panel?.makeKeyAndOrderFront(nil)
        }
    }

    func close() {
        panel?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if case .review = controller.state {
            controller.dismissReview(deleteSource: true)
        }
    }
}

private struct ShortRecordingPanelView: View {
    @ObservedObject var controller: ShortRecordingController
    let onClose: () -> Void
    @State private var trimStart: Double = 0
    @State private var trimEnd: Double = 1
    @State private var exportStatus: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch controller.state {
            case .idle, .selecting:
                Text("准备框选单屏录制区域（最长 60 秒，无声 MP4）。")
                    .font(.callout).foregroundStyle(.secondary)
            case .preparing:
                ProgressView("正在准备录制会话…")
            case .recording:
                HStack {
                    Circle().fill(Color.red).frame(width: 10, height: 10)
                    Text(String(format: "正在录制 · %.1f / 60.0 秒", controller.elapsedSeconds))
                        .font(.system(.headline, design: .monospaced))
                    Spacer()
                    Button("停止录制") { controller.stop(reason: .userRequested) }
                        .keyboardShortcut(.defaultAction)
                }
            case .finalizing:
                ProgressView("正在收尾写入 MP4…")
            case .review(_, let url, let duration):
                Text(String(format: "录制完成（总时长 %.2f 秒）", duration)).font(.headline)
                HStack {
                    Text(String(format: "起点 %.1fs", trimStart)).font(.caption.monospacedDigit())
                    Slider(value: $trimStart, in: 0...max(0.3, duration - 0.3))
                }
                HStack {
                    Text(String(format: "终点 %.1fs", min(trimEnd, duration))).font(.caption.monospacedDigit())
                    Slider(value: $trimEnd, in: min(duration, trimStart + 0.3)...max(0.3, duration))
                }
                .onAppear {
                    trimStart = 0
                    trimEnd = duration
                }
                HStack(spacing: 10) {
                    Button("保存 MP4…") {
                        saveVideo(sourceURL: url, duration: duration)
                    }
                    Button("关闭") {
                        controller.dismissReview(deleteSource: true)
                        onClose()
                    }
                }
            }
            if let msg = exportStatus ?? controller.statusMessage {
                Text(msg).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(minWidth: 360, minHeight: 180)
    }

    private func saveVideo(sourceURL: URL, duration: TimeInterval) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "XTools-Recording.mp4"
        panel.allowedContentTypes = [.mpeg4Movie]
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let start = trimStart
        let end = min(max(trimEnd, start + 0.3), duration)
        Task {
            do {
                _ = try await ShortRecordingOutput.exportTrimmed(sourceURL, range: start...end, to: dest)
                exportStatus = "已保存到 \(dest.lastPathComponent)"
            } catch {
                exportStatus = error.localizedDescription
            }
        }
    }
}
