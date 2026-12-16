import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import QuickLook
import QuartzCore

private extension Notification.Name {
    static let shelfPreview = Notification.Name("XTools.Shelf.PreviewSelected")
    static let shelfWillCollapse = Notification.Name("XTools.Shelf.WillCollapse")
}

private final class ShelfFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var collapse: (() -> Void)?
    override func miniaturize(_ sender: Any?) { collapse?() }
    override func performMiniaturize(_ sender: Any?) { collapse?() }

    // The nonactivating shelf can be key while XTools has no application menu.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.charactersIgnoringModifiers == "w",
           event.modifierFlags.intersection([.command, .option, .shift, .control]) == .command {
            if !event.isARepeat { performClose(nil) }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 49,
           event.modifierFlags.intersection([.command, .option, .shift, .control]).isEmpty {
            if !event.isARepeat { NotificationCenter.default.post(name: .shelfPreview, object: self) }
            return
        }
        if event.type == .leftMouseDown,
           let closeButton = standardWindowButton(.closeButton),
           !closeButton.isHidden {
            let pointInButton = closeButton.convert(event.locationInWindow, from: nil)
            if closeButton.bounds.contains(pointInButton) {
                performClose(nil)
                return
            }
        }
        super.sendEvent(event)
    }
}

@MainActor
final class ShelfPanel: NSObject, NSWindowDelegate {
    let store: ShelfStore
    let drag: ShelfFileDrag
    private var panel: NSPanel?
    private var tab: NSPanel?
    private var collapsed = false
    private var captureHidden = false
    private var focusAfterCapture = false
    private var transition = 0
    private var pinTask: Task<Void, Error>?
    private var restoreFrame: CGRect?
    var onPin: ((UUID) async throws -> Void)?

    var isOpen: Bool { panel?.isVisible == true || tab?.isVisible == true }

    init(store: ShelfStore? = nil, drag: ShelfFileDrag? = nil) {
        self.store = store ?? ShelfStore()
        self.drag = drag ?? ShelfFileDrag()
        super.init()
    }

    func show(on screen: NSScreen? = nil) {
        if panel == nil {
            let rect = NSRect(x: 0, y: 0, width: 360, height: 420)
            let p = ShelfFloatingPanel(
                contentRect: rect,
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .utilityWindow, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.title = "暂存架"
            p.animationBehavior = .none
            p.minSize = NSSize(width: 360, height: 370)
            p.level = .floating
            p.isReleasedWhenClosed = false
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            p.delegate = self
            p.collapse = { [weak self] in self?.collapse() }
            p.contentView = NSHostingView(rootView: ShelfPanelView(store: store, drag: drag,
                onCollapse: { [weak self] in self?.collapse() },
                onPin: { [weak self] id in
                    guard let self, let action = self.onPin, !self.captureHidden,
                          self.panel?.isVisible == true else { throw CancellationError() }
                    let ticket = self.transition
                    let task = Task { @MainActor in try await action(id) }
                    self.pinTask = task
                    defer { if self.transition == ticket { self.pinTask = nil } }
                    try await task.value
                    guard ticket == self.transition else { throw CancellationError() }
                }))
            p.contentView?.wantsLayer = true
            panel = p
        }
        if captureHidden { focusAfterCapture = true }
        _ = store.validatedItems()
        if collapsed { expand(); return }
        if panel?.isVisible != true { repositionIfNeeded(preferredScreen: screen) }
        if !captureHidden && NSApp.activationPolicy() != .prohibited { panel?.makeKeyAndOrderFront(nil) }
    }

    private func animate(_ panel: NSPanel, opening: Bool, completion: @escaping () -> Void) {
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.0 : 0.24
        let distance = panel.frame.width + 22
        if let layer = panel.contentView?.layer, duration > 0 {
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = opening ? distance : 0
            slide.toValue = opening ? 0 : distance
            slide.duration = duration
            slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.75, 0.25, 1)
            layer.add(slide, forKey: "shelfSlide")
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().alphaValue = opening ? 1 : 0
        } completionHandler: { Task { @MainActor in completion() } }
    }

    private func cancelPendingPin() {
        transition &+= 1
        pinTask?.cancel()
        pinTask = nil
    }

    private func collapse() {
        guard !collapsed, !captureHidden, let panel, let screen = panel.screen ?? NSScreen.main else { return }
        NotificationCenter.default.post(name: .shelfWillCollapse, object: store)
        restoreFrame = panel.frame
        collapsed = true
        cancelPendingPin()
        let ticket = transition
        if tab == nil {
            let slot = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 36, height: 56),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            slot.title = "暂存架侧边按钮"
            slot.level = .floating
            slot.isOpaque = false
            slot.backgroundColor = .clear
            slot.hidesOnDeactivate = false
            slot.isReleasedWhenClosed = false
            slot.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            slot.contentView = NSHostingView(rootView: ShelfEdgeButton(store: store) { [weak self] in self?.expand() })
            tab = slot
        }
        positionTab(in: screen.visibleFrame)
        tab?.orderFrontRegardless()
        panel.ignoresMouseEvents = true
        animate(panel, opening: false) { [weak self, weak panel] in
            guard let self, self.transition == ticket else { return }
            panel?.orderOut(nil)
        }
    }

    private func positionTab(in visible: CGRect) {
        guard let tab else { return }
        let y = (restoreFrame?.midY ?? visible.midY) - tab.frame.height / 2
        tab.setFrameOrigin(CGPoint(x: visible.maxX - tab.frame.width,
                                    y: max(visible.minY, min(y, visible.maxY - tab.frame.height))))
    }

    private func expand() {
        guard let panel, collapsed else { return }
        cancelPendingPin()
        collapsed = false
        tab?.orderOut(nil)
        if let frame = restoreFrame { panel.setFrame(frame, display: false) }
        repositionIfNeeded()
        panel.ignoresMouseEvents = false
        panel.alphaValue = 1
        guard !captureHidden else { return }
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        animate(panel, opening: true) {}
    }

    func setCaptureHidden(_ hide: Bool) {
        guard captureHidden != hide else { return }
        captureHidden = hide
        guard let panel else { return }
        cancelPendingPin()
        if hide {
            panel.orderOut(nil)
            tab?.orderOut(nil)
        } else if collapsed {
            tab?.orderFrontRegardless()
        } else {
            panel.alphaValue = 1
            if focusAfterCapture { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
            focusAfterCapture = false
        }
    }

    func repositionIfNeeded(preferredScreen: NSScreen? = nil) {
        guard let panel else { return }
        let target = preferredScreen ?? panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = target?.visibleFrame else { return }
        if collapsed { positionTab(in: visible) }
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) }) || preferredScreen != nil {
            let origin = CGPoint(
                x: visible.maxX - panel.frame.width - 20,
                y: visible.minY + (visible.height - panel.frame.height) / 2
            )
            panel.setFrameOrigin(origin)
        }
    }

    func close() {
        cancelPendingPin()
        tab?.close()
        tab = nil
        restoreFrame = nil
        collapsed = false
        focusAfterCapture = false
        panel?.orderOut(nil)
        panel?.delegate = nil
        panel?.contentView = nil
        panel = nil
        ShelfThumbnailCache.clear()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if store.isEmpty { close() } else { collapse() }
        return false
    }

    func shutdown() {
        close()
        store.cleanupSession()
        drag.shutdown()
    }
}

private struct ShelfEdgeButton: View {
    @ObservedObject var store: ShelfStore
    let expand: () -> Void

    var body: some View {
        Button(action: expand) {
            VStack(spacing: 3) {
                Image(systemName: "tray.full.fill").font(.system(size: 15))
                Text("\(store.items.count)").font(.caption.bold().monospacedDigit())
            }
            .foregroundStyle(.primary)
            .frame(width: 36, height: 56)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("展开暂存架，\(store.items.count) 项")
        .help("展开暂存架")
    }
}

@MainActor enum ShelfThumbnailCache {
    static let budget = 4 * 1024 * 1024
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = budget
        cache.countLimit = 40
        return cache
    }()
    private static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "xtools.shelf.thumbnails"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "tif", "bmp"]
    private static var generation = 0

    static func clear() {
        generation &+= 1
        cache.removeAllObjects()
    }

    static func evict(_ item: ShelfItem) { cache.removeObject(forKey: key(item)) }

    static func isImageItem(_ item: ShelfItem) -> Bool {
        imageExtensions.contains(item.fileURL.pathExtension.lowercased())
    }

    private static func key(_ item: ShelfItem) -> NSString {
        "\(item.id)-\(item.revision?.uuidString ?? "file")-120" as NSString
    }

    static func cached(_ item: ShelfItem) -> NSImage? {
        item.isInvalid || item.superseded ? nil : cache.object(forKey: key(item))
    }

    static func thumbnail(for item: ShelfItem) async -> NSImage? {
        guard !item.isInvalid, !item.superseded, isImageItem(item) else { return nil }
        if let cached = cached(item) { return cached }
        let version = generation
        let url = item.fileURL
        let image: CGImage? = await withCheckedContinuation { continuation in
            workers.addOperation {
                autoreleasepool {
                    let options: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceShouldCacheImmediately: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 120
                    ]
                    let source = CGImageSourceCreateWithURL(url as CFURL, nil)
                    let thumb = source.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }
                    continuation.resume(returning: thumb)
                }
            }
        }
        guard !Task.isCancelled, generation == version, let image else { return nil }
        let thumbnail = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        cache.setObject(thumbnail, forKey: key(item), cost: image.bytesPerRow * image.height)
        return thumbnail
    }

    static func dragImage(for item: ShelfItem) -> NSImage {
        let source = cached(item) ?? NSImage(systemSymbolName: "doc.fill", accessibilityDescription: "文件")!
        let copy = source.copy() as? NSImage ?? NSImage(size: NSSize(width: 56, height: 56))
        let scale = 56 / max(1, source.size.width, source.size.height)
        copy.size = NSSize(width: max(24, source.size.width * scale), height: max(24, source.size.height * scale))
        return copy
    }
}

private struct ShelfThumbnail: View {
    let item: ShelfItem
    @State private var thumbnail: NSImage?
    var body: some View {
        Group {
            if let thumbnail, !item.isInvalid, !item.superseded {
                Image(nsImage: thumbnail).resizable().scaledToFit()
            } else {
                Image(systemName: item.superseded ? "lock.shield" : item.isNote ? "doc.text" : "doc")
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: item) {
            thumbnail = nil
            let next = await ShelfThumbnailCache.thumbnail(for: item)
            if !Task.isCancelled { thumbnail = next }
        }
    }
}

private final class ShelfRowDragNSView: NSView, NSDraggingSource {
    var onSelect: ((Bool) -> Void)?
    var onBeginDrag: (() -> (lease: ShelfDeliveryLease, items: [ShelfItem])?)?
    var onCompleteDrag: ((UUID, Bool) -> Void)?

    private var mouseDownEvent: NSEvent?
    private var didStartDrag = false
    private var activeLeaseID: UUID?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let down = mouseDownEvent else { return }
        let dx = event.locationInWindow.x - down.locationInWindow.x
        let dy = event.locationInWindow.y - down.locationInWindow.y
        guard hypot(dx, dy) >= 3 else { return }
        didStartDrag = true

        guard let payload = onBeginDrag?() else { return }
        activeLeaseID = payload.lease.id

        var draggingItems: [NSDraggingItem] = []
        let basePoint = convert(down.locationInWindow, from: nil)

        for (index, url) in payload.lease.urls.enumerated() {
            let shelfItem = index < payload.items.count ? payload.items[index] : payload.items.first
            let pbItem = NSPasteboardItem()
            // Always provide file URL for Finder, browsers, chat apps, mail attachments.
            pbItem.setString(url.absoluteString, forType: .fileURL)

            if payload.lease.urls.count == 1, let shelfItem, ShelfThumbnailCache.isImageItem(shelfItem) {
                CaptureTransfer.offer(url, on: pbItem) {
                    if case .finder(let identity) = shelfItem.source { return identity.isStillValid() }
                    return true
                }
            }

            let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
            let preview = shelfItem.map { ShelfThumbnailCache.dragImage(for: $0) }
                ?? NSWorkspace.shared.icon(forFile: url.path)
            let offset = CGFloat(min(index, 4)) * 6
            let frame = NSRect(
                x: basePoint.x - preview.size.width / 2 + offset,
                y: basePoint.y - preview.size.height / 2 - offset,
                width: preview.size.width,
                height: preview.size.height
            )
            dragItem.setDraggingFrame(frame, contents: preview)
            draggingItems.append(dragItem)
        }

        guard !draggingItems.isEmpty else {
            onCompleteDrag?(payload.lease.id, false)
            activeLeaseID = nil
            return
        }

        let session = beginDraggingSession(with: draggingItems, event: down, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = draggingItems.count > 1 ? .pile : .none
    }

    override func mouseUp(with event: NSEvent) {
        if !didStartDrag {
            let toggleMulti = event.modifierFlags.contains(.command) || event.modifierFlags.contains(.shift)
            onSelect?(toggleMulti)
        }
        mouseDownEvent = nil
        didStartDrag = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .generic] : [.copy]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if let id = activeLeaseID {
            activeLeaseID = nil
            onCompleteDrag?(id, !operation.isEmpty)
        }
    }
}

private struct ShelfRowDragOverlay: NSViewRepresentable {
    let onSelect: (Bool) -> Void
    let onBeginDrag: () -> (lease: ShelfDeliveryLease, items: [ShelfItem])?
    let onCompleteDrag: (UUID, Bool) -> Void

    func makeNSView(context: Context) -> ShelfRowDragNSView {
        let view = ShelfRowDragNSView()
        view.onSelect = onSelect
        view.onBeginDrag = onBeginDrag
        view.onCompleteDrag = onCompleteDrag
        return view
    }

    func updateNSView(_ nsView: ShelfRowDragNSView, context: Context) {
        nsView.onSelect = onSelect
        nsView.onBeginDrag = onBeginDrag
        nsView.onCompleteDrag = onCompleteDrag
    }
}

private struct ShelfPanelView: View {
    @ObservedObject var store: ShelfStore
    let drag: ShelfFileDrag
    let onCollapse: () -> Void
    let onPin: (UUID) async throws -> Void
    @State private var pinning: UUID?
    @State private var selectedIDs: Set<UUID> = []
    @State private var notice: String?
    @State private var preview: URL?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("\(store.items.count)/\(store.maxItemsLimit)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if selectedIDs.count == 1, let id = selectedIDs.first {
                    if let item = store.items.first(where: { $0.id == id }), ShelfThumbnailCache.isImageItem(item) {
                        Button { pin(id) } label: { Image(systemName: "pin") }
                            .disabled(item.isInvalid || pinning != nil)
                            .accessibilityLabel("钉图")
                            .help("钉图")
                            .controlSize(.small)
                    }
                    Button { previewSelected(id) } label: { Image(systemName: "eye") }
                        .help("快速查看（空格）")
                        .accessibilityLabel("快速查看")
                        .controlSize(.small)
                }
                if !selectedIDs.isEmpty {
                    Button("移除所选(\(selectedIDs.count))") {
                        store.remove(ids: selectedIDs)
                        selectedIDs.removeAll()
                        notice = nil
                    }
                    .controlSize(.small)
                }
                Button("清空") {
                    store.clear()
                    selectedIDs.removeAll()
                    notice = nil
                }
                .controlSize(.small)
                .disabled(store.items.isEmpty)
                Button(action: onCollapse) {
                    Image(systemName: "sidebar.right").accessibilityHidden(true)
                }.controlSize(.small).help("收起到屏幕右侧").accessibilityLabel("收起到屏幕右侧")
            }

            if let issue = store.storageIssue {
                Text(issue).font(.caption).foregroundStyle(.orange)
            } else if let notice {
                Text(notice).font(.caption).foregroundStyle(.orange)
            } else {
                Text("截图和文字保存在本机，Finder 文件只保留引用。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if store.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary)
                    Text("从截图结果卡或 Finder 右键「放到暂存架」添加内容。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Text("按住任意条目即可直接拖向文档、浏览器或聊天窗口。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 12)
            } else {
                Text("拖到目标应用 · ⌘ 点击多选 · 空格预览")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(store.items) { item in
                            shelfRow(for: item)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(12)
        .frame(minWidth: 340, minHeight: 340)
        .onReceive(store.$selection) { selectedIDs = $0 }
        .onAppear { focused = true }
        .onReceive(NotificationCenter.default.publisher(for: .shelfWillCollapse)) { note in
            if note.object as? ShelfStore === store { preview = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: .shelfPreview)) { _ in
            if preview != nil { preview = nil }
            else if selectedIDs.count == 1, let id = selectedIDs.first { previewSelected(id) }
            else { notice = "请先选中一项，再按空格预览。" }
        }
        .focusable()
        .focused($focused)
        .xtoolsFocusEffectDisabled()
        .xtoolsOnSpaceKey {
            guard let id = selectedIDs.first, selectedIDs.count == 1 else { return false }
            previewSelected(id)
            return true
        }
        .quickLookPreview($preview)
        .xtoolsOnChange(of: store.items) { before, current in
            selectedIDs.formIntersection(Set(current.map(\.id)))
            if let preview, !current.contains(where: { !$0.isInvalid && $0.fileURL == preview }) { self.preview = nil }
            for old in before where !current.contains(old) { ShelfThumbnailCache.evict(old) }
        }
    }

    private func previewSelected(_ id: UUID) {
        guard let item = store.validatedItems(ids: [id]).first else {
            notice = "此项已失效或有新版，请更新后再预览。"
            return
        }
        preview = item.fileURL
    }

    private func pin(_ id: UUID) {
        guard pinning == nil else { return }
        pinning = id
        Task { @MainActor in
            defer { pinning = nil }
            do { try await onPin(id); notice = nil; onCollapse() }
            catch is CancellationError { }
            catch { notice = error.localizedDescription }
        }
    }

    private func shelfRow(for item: ShelfItem) -> some View {
        let selected = selectedIDs.contains(item.id)
        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(0.06))
                ShelfThumbnail(item: item)
                    .id(item.fileURL)
                    .padding(2)
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))

            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if item.isInvalid {
                    Text(item.superseded ? "已有新版，请重新入架" : "源文件已失效")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                } else {
                    Text(subtitle(for: item))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            Image(systemName: "line.3.horizontal")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .help("按住拖向目标文档")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(selected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: 1)
        )
        .overlay(
            ShelfRowDragOverlay(
                onSelect: { toggleMulti in
                    if toggleMulti {
                        if selectedIDs.contains(item.id) { selectedIDs.remove(item.id) }
                        else { selectedIDs.insert(item.id) }
                    } else {
                        selectedIDs = [item.id]
                    }
                    focused = true
                    notice = nil
                },
                onBeginDrag: {
                    let ids = selectedIDs.contains(item.id) ? Array(selectedIDs) : [item.id]
                    let valid = store.validatedItems(ids: ids)
                    if !valid.isEmpty, valid.count != ids.count {
                        notice = "\(valid.count) 项可拖，\(ids.count - valid.count) 项已失效，请重新选择。"
                        return nil
                    }
                    guard !valid.isEmpty else {
                        notice = "所选项已失效，无法拖出。"
                        return nil
                    }
                    do {
                        let lease = try drag.begin(items: valid)
                        notice = nil
                        return (lease, valid)
                    } catch {
                        notice = error.localizedDescription
                        return nil
                    }
                },
                onCompleteDrag: { leaseID, accepted in
                    drag.complete(leaseID: leaseID, accepted: accepted)
                }
            )
        )
        .contextMenu {
            if ShelfThumbnailCache.isImageItem(item) {
                Button("钉图") { pin(item.id) }.disabled(item.isInvalid || pinning != nil)
            }
            Button("快速查看") { previewSelected(item.id) }.disabled(item.isInvalid)
            Button("在 Finder 中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
            }.disabled(item.isInvalid || item.superseded)
            Button("从暂存架移除", role: .destructive) {
                store.remove(ids: [item.id])
                selectedIDs.remove(item.id)
            }
        }
    }

    private func subtitle(for item: ShelfItem) -> String {
        switch item.source {
        case .capture(_, _, let bytes):
            if item.isNote { return "已校对文字 · UTF-8" }
            let kb = max(1, bytes / 1024)
            return "截图 · \(kb) KB"
        case .finder(let identity):
            return identity.url.deletingLastPathComponent().lastPathComponent
        }
    }
}
