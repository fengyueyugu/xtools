import AppKit
import SwiftUI

@MainActor
final class ShelfPanel: NSObject, NSWindowDelegate {
    let store: ShelfStore
    let drag: ShelfFileDrag
    private var panel: NSPanel?

    var isOpen: Bool { panel?.isVisible == true }

    init(store: ShelfStore? = nil, drag: ShelfFileDrag? = nil) {
        self.store = store ?? ShelfStore()
        self.drag = drag ?? ShelfFileDrag()
        super.init()
    }

    func show(on screen: NSScreen? = nil) {
        if panel == nil {
            let rect = NSRect(x: 0, y: 0, width: 340, height: 380)
            let p = NSPanel(
                contentRect: rect,
                styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.title = "临时架"
            p.level = .floating
            p.isReleasedWhenClosed = false
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            p.delegate = self
            p.contentView = NSHostingView(rootView: ShelfPanelView(store: store, drag: drag))
            panel = p
        }
        repositionIfNeeded(preferredScreen: screen)
        if NSApp.activationPolicy() != .prohibited {
            panel?.orderFrontRegardless()
        }
    }

    func repositionIfNeeded(preferredScreen: NSScreen? = nil) {
        guard let panel else { return }
        let target = preferredScreen ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = target?.visibleFrame else { return }
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) }) || preferredScreen != nil {
            let origin = CGPoint(
                x: visible.maxX - panel.frame.width - 20,
                y: visible.minY + (visible.height - panel.frame.height) / 2
            )
            panel.setFrameOrigin(origin)
        }
    }

    func close() {
        panel?.orderOut(nil)
    }

    func shutdown() {
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        store.cleanupSession()
        drag.cleanupAllLeases()
    }
}

private struct ShelfPanelView: View {
    @ObservedObject var store: ShelfStore
    let drag: ShelfFileDrag
    @State private var selectedIDs: Set<UUID> = []
    @State private var notice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("共 \(store.items.count) / \(store.maxItemsLimit) 项")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("移除所选") {
                    store.remove(ids: selectedIDs)
                    selectedIDs.removeAll()
                }
                .controlSize(.small)
                .disabled(selectedIDs.isEmpty)

                Button("清空") {
                    store.clear()
                    selectedIDs.removeAll()
                }
                .controlSize(.small)
                .disabled(store.items.isEmpty)
            }

            if let notice {
                Text(notice).font(.caption).foregroundStyle(.orange)
            }

            if store.items.isEmpty {
                Text("从截图结果卡或 Finder 右键「放到临时架」添加内容，支持多选拖出。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(store.items, selection: $selectedIDs) { item in
                    HStack(spacing: 8) {
                        Image(systemName: item.isInvalid ? "exclamationmark.triangle.fill" : "doc.fill")
                            .foregroundStyle(item.isInvalid ? Color.orange : Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.displayName).font(.callout).lineLimit(1)
                            if item.isInvalid {
                                Text("已失效").font(.caption2).foregroundStyle(.orange)
                            }
                        }
                        Spacer()
                    }
                    .onDrag {
                        let ids = selectedIDs.contains(item.id) ? Array(selectedIDs) : [item.id]
                        let valid = store.validatedItems(ids: ids)
                        if let lease = try? drag.begin(items: valid), let first = lease.urls.first {
                            return NSItemProvider(object: first as NSURL)
                        }
                        notice = "无法创建拖出副本"
                        return NSItemProvider()
                    }
                }
            }
        }
        .padding(12)
        .frame(minWidth: 320, minHeight: 300)
    }
}
