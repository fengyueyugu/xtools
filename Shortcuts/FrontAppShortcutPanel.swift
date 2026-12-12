import AppKit
import SwiftUI

@MainActor
final class FrontAppShortcutPanel: NSObject, NSWindowDelegate {
    let model: FrontAppShortcutModel
    private var panel: NSPanel?
    private var headlessOpen = false
    private var previousApp: NSRunningApplication?
    private let onCheckConflict: (ShortcutChord) -> Void
    private var keyMonitor: Any?

    var isOpen: Bool { panel?.isVisible == true || headlessOpen }

    init(
        model: FrontAppShortcutModel? = nil,
        onCheckConflict: @escaping (ShortcutChord) -> Void
    ) {
        self.model = model ?? FrontAppShortcutModel()
        self.onCheckConflict = onCheckConflict
        super.init()
    }

    func show(app: ShortcutRunningApp, previousApp: NSRunningApplication? = nil) {
        self.previousApp = previousApp
        model.open(for: app)

        if NSApp.activationPolicy() == .prohibited {
            headlessOpen = true
            return
        }

        if panel == nil {
            let rect = NSRect(x: 0, y: 0, width: 520, height: 420)
            let p = NSPanel(
                contentRect: rect,
                styleMask: [.titled, .closable, .resizable, .utilityWindow],
                backing: .buffered,
                defer: false
            )
            p.title = "当前应用快捷键速查"
            p.level = .floating
            p.isReleasedWhenClosed = false
            p.delegate = self
            p.center()
            let view = FrontAppShortcutPanelView(
                model: model,
                onCheckConflict: { [weak self] chord in
                    self?.close(restoreFocus: false)
                    self?.onCheckConflict(chord)
                },
                onClose: { [weak self] in
                    self?.close(restoreFocus: true)
                }
            )
            p.contentView = NSHostingView(rootView: view)
            panel = p
        }

        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53, let panel = self?.panel, event.window === panel,
                   (panel.firstResponder as? NSTextView)?.hasMarkedText() != true {
                    MainActor.assumeIsolated { self?.close(restoreFocus: true) }
                    return nil
                }
                return event
            }
        }

        if NSApp.activationPolicy() != .prohibited {
            NSApp.activate(ignoringOtherApps: true)
            panel?.makeKeyAndOrderFront(nil)
        }
    }

    func close(restoreFocus: Bool = true) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        let target = previousApp
        previousApp = nil
        headlessOpen = false
        model.close()
        panel?.orderOut(nil)
        if restoreFocus, let target,
           target.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           NSApp.isActive {
            target.activate()
        }
    }

    func windowWillClose(_ notification: Notification) {
        close(restoreFocus: true)
    }
}

private struct FrontAppShortcutPanelView: View {
    @ObservedObject var model: FrontAppShortcutModel
    @State private var selectedID: String?
    let onCheckConflict: (ShortcutChord) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.targetApp?.name ?? "未检测到前台应用")
                        .font(.headline)
                    if let app = model.targetApp {
                        Text("\(app.id) · 仅显示该应用可读菜单与专属配置")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("刷新") { model.refresh() }
                    .controlSize(.small)
                Button("关闭") { onClose() }
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }

            if let app = model.targetApp, let note = model.report?.unavailable[app.id] {
                Label(note, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            TextField("按动作名称、菜单路径或组合键筛选…", text: $model.query)
                .textFieldStyle(.roundedBorder)

            if model.isLoading {
                ProgressView("正在读取当前应用菜单…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let rows = model.filteredMatches
                if rows.isEmpty {
                    Text("未找到匹配的快捷键条目。")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(rows, selection: $selectedID) { item in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.fact.action).font(.callout.weight(.medium))
                                HStack(spacing: 6) {
                                    if !item.fact.path.isEmpty {
                                        Text(item.fact.path).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Text(item.fact.source).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text(item.fact.chord.displayName)
                                .font(.system(.callout, design: .monospaced).weight(.semibold))
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                            Button("查冲突") {
                                onCheckConflict(item.fact.chord)
                            }
                            .controlSize(.small)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .padding(14)
        .frame(minWidth: 480, minHeight: 360)
    }
}
