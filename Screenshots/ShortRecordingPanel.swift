import AppKit
import AVFoundation
import AVKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Live Recording Border Overlay

@MainActor
private final class ShortRecordingBorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill()

        let inset: CGFloat = 3.0
        let r = bounds.insetBy(dx: inset, dy: inset)
        guard r.width > 12, r.height > 12 else { return }

        // Soft outer contrast stroke so border reads clearly on both light and dark wallpapers
        let outerPath = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        NSColor.black.withAlphaComponent(0.30).setStroke()
        outerPath.lineWidth = 3.5
        outerPath.stroke()

        // Clean solid crimson hairline frame
        let innerPath = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        NSColor(calibratedRed: 0.94, green: 0.27, blue: 0.29, alpha: 0.90).setStroke()
        innerPath.lineWidth = 1.75
        innerPath.stroke()

        // Subtle viewfinder corner brackets for precision framing
        let cornerLen = min(18, min(r.width, r.height) * 0.22)
        let bracket = NSBezierPath()
        bracket.lineCapStyle = .round
        bracket.lineJoinStyle = .round
        bracket.lineWidth = 3.0

        // Bottom-left
        bracket.move(to: NSPoint(x: r.minX, y: r.minY + cornerLen))
        bracket.line(to: NSPoint(x: r.minX, y: r.minY))
        bracket.line(to: NSPoint(x: r.minX + cornerLen, y: r.minY))
        // Bottom-right
        bracket.move(to: NSPoint(x: r.maxX - cornerLen, y: r.minY))
        bracket.line(to: NSPoint(x: r.maxX, y: r.minY))
        bracket.line(to: NSPoint(x: r.maxX, y: r.minY + cornerLen))
        // Top-left
        bracket.move(to: NSPoint(x: r.minX, y: r.maxY - cornerLen))
        bracket.line(to: NSPoint(x: r.minX, y: r.maxY))
        bracket.line(to: NSPoint(x: r.minX + cornerLen, y: r.maxY))
        // Top-right
        bracket.move(to: NSPoint(x: r.maxX - cornerLen, y: r.maxY))
        bracket.line(to: NSPoint(x: r.maxX, y: r.maxY))
        bracket.line(to: NSPoint(x: r.maxX, y: r.maxY - cornerLen))

        NSColor(calibratedRed: 1.0, green: 0.31, blue: 0.32, alpha: 0.98).setStroke()
        bracket.stroke()
    }
}

@MainActor
final class ShortRecordingBorderOverlay {
    private var window: NSPanel?

    func show(around rect: CGRect) {
        guard NSApp.activationPolicy() != .prohibited else { return }
        let frame = rect.standardized.insetBy(dx: -5, dy: -5)
        guard frame.width > 10, frame.height > 10 else { return }

        if window == nil {
            let p = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.level = .floating
            p.isReleasedWhenClosed = false
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            p.contentView = ShortRecordingBorderView(frame: NSRect(origin: .zero, size: frame.size))
            window = p
        } else {
            window?.setFrame(frame, display: true)
            window?.contentView?.frame = NSRect(origin: .zero, size: frame.size)
            window?.contentView?.needsDisplay = true
        }
        window?.orderFrontRegardless()
    }

    func hide() {
        window?.orderOut(nil)
        window?.close()
        window = nil
    }
}

// MARK: - Short Recording Panel

@MainActor
final class ShortRecordingPanel: NSObject, NSWindowDelegate {
    let controller: ShortRecordingController
    private var panel: NSPanel?
    private let borderOverlay = ShortRecordingBorderOverlay()
    private var cancellables: Set<AnyCancellable> = []

    init(controller: ShortRecordingController) {
        self.controller = controller
        super.init()

        controller.$activeRegionRect
            .receive(on: RunLoop.main)
            .sink { [weak self] rect in
                if let rect {
                    self?.borderOverlay.show(around: rect)
                    self?.positionNearRegion(rect)
                } else {
                    self?.borderOverlay.hide()
                }
            }
            .store(in: &cancellables)

        controller.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                self?.resizePanel(for: state)
            }
            .store(in: &cancellables)
    }

    var isVisible: Bool { panel?.isVisible == true }

    func show() {
        if panel == nil {
            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 340, height: 84),
                styleMask: [.titled, .closable, .fullSizeContentView, .utilityWindow],
                backing: .buffered,
                defer: false
            )
            p.title = "录制视频"
            p.titlebarAppearsTransparent = true
            p.titleVisibility = .hidden
            p.level = .floating
            p.isReleasedWhenClosed = false
            p.hidesOnDeactivate = false
            p.isMovableByWindowBackground = true
            p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            p.delegate = self
            p.center()
            p.contentView = NSHostingView(rootView: ShortRecordingPanelView(controller: controller) { [weak self] in
                self?.close()
            })
            panel = p
        }
        resizePanel(for: controller.state)
        if let rect = controller.activeRegionRect {
            borderOverlay.show(around: rect)
            positionNearRegion(rect)
        }
        if NSApp.activationPolicy() != .prohibited {
            NSApp.activate(ignoringOtherApps: true)
            panel?.makeKeyAndOrderFront(nil)
        }
    }

    private func positionNearRegion(_ regionRect: CGRect) {
        guard let panel, controller.state == .preparing || controller.state == .recording else { return }
        let screen = NSScreen.screens.first { $0.frame.intersects(regionRect) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        let x = min(max(visible.minX + 12, regionRect.midX - size.width / 2), visible.maxX - size.width - 12)
        // Prefer placing cleanly below the recorded region; fall back above, then top-center of screen
        let belowY = regionRect.minY - size.height - 14
        let aboveY = regionRect.maxY + 14
        let y: CGFloat
        if belowY >= visible.minY + 8 {
            y = belowY
        } else if aboveY + size.height <= visible.maxY - 8 {
            y = aboveY
        } else {
            y = visible.maxY - size.height - 18
        }
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func resizePanel(for state: ShortRecordingState) {
        guard let panel else { return }
        let targetSize: NSSize
        switch state {
        case .review:
            targetSize = NSSize(width: 580, height: 486)
        case .recording, .preparing, .finalizing:
            targetSize = NSSize(width: 340, height: 84)
        case .idle, .selecting:
            targetSize = NSSize(width: 340, height: 84)
        }
        if abs(panel.frame.width - targetSize.width) > 4 || abs(panel.frame.height - targetSize.height) > 4 {
            if case .review = state {
                let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
                let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
                let origin = NSPoint(
                    x: visible.midX - targetSize.width / 2,
                    y: visible.midY - targetSize.height / 2
                )
                panel.setFrame(NSRect(origin: origin, size: targetSize), display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            } else {
                let old = panel.frame
                let origin = NSPoint(x: old.midX - targetSize.width / 2, y: old.midY - targetSize.height / 2)
                panel.setFrame(NSRect(origin: origin, size: targetSize), display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            }
        }
    }

    func close() {
        borderOverlay.hide()
        panel?.orderOut(nil)
        if controller.state == .idle || controller.state.isReviewing {
            panel?.delegate = nil
            panel?.contentView = nil
            panel = nil
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { !controller.exporting }

    func windowWillClose(_ notification: Notification) {
        borderOverlay.hide()
        switch controller.state {
        case .recording, .preparing:
            controller.stop(reason: .userRequested)
            controller.cancelSelection()
        case .review:
            // Closing a window hides the work; discarding is a separate explicit action.
            break
        default: break
        }
        panel?.contentView = nil
        panel = nil
    }
}

// MARK: - Embedded AVPlayer Preview

private struct RecordingPlayerPreview: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = false
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}

// MARK: - QuickTime-style Drag-to-Trim Filmstrip Timeline

// Only one request may be in flight. A release always replaces a pending coarse seek.
@MainActor final class RecordingScrubber {
    typealias Seek = (Double, Bool, @escaping @MainActor () -> Void) -> Void
    private var pending: (Double, Bool)?
    private var ticket: UUID?
    var seek: Seek?
    var active: Bool { ticket != nil }

    func move(to seconds: Double, final: Bool) {
        guard seconds.isFinite else { return }
        pending = (max(0, seconds), final)
        drain()
    }

    private func drain() {
        guard ticket == nil, let pending, let seek else { return }
        self.pending = nil
        let id = UUID()
        ticket = id
        seek(pending.0, pending.1) { [weak self] in
            guard let self, self.ticket == id else { return }
            self.ticket = nil
            self.drain()
        }
    }

    func reset() {
        ticket = nil
        pending = nil
    }
}

private struct VideoTrimTimelineBar: View {
    let duration: TimeInterval
    let thumbnails: [NSImage]
    let currentTime: Double
    @Binding var trimStart: Double
    @Binding var trimEnd: Double
    let onScrub: (Double, Bool) -> Void

    private let minSegment: Double = 0.3
    private let handleWidth: CGFloat = 15
    private let trimAccent = Color(red: 0.96, green: 0.72, blue: 0.16)

    var body: some View {
        GeometryReader { geo in
            let totalWidth = max(1, geo.size.width)
            let safeDuration = max(minSegment, duration)
            let startX = CGFloat(min(max(0, trimStart / safeDuration), 1)) * totalWidth
            let endX = CGFloat(min(max(0, trimEnd / safeDuration), 1)) * totalWidth
            let playheadX = CGFloat(min(max(0, currentTime / safeDuration), 1)) * totalWidth
            let selectedWidth = max(handleWidth * 2, endX - startX)

            ZStack(alignment: .leading) {
                // Filmstrip background (click or drag anywhere inside to scrub)
                HStack(spacing: 0) {
                    if thumbnails.isEmpty {
                        Rectangle().fill(Color.primary.opacity(0.08))
                    } else {
                        ForEach(Array(thumbnails.enumerated()), id: \.offset) { _, img in
                            Image(nsImage: img)
                                .resizable()
                                .scaledToFill()
                                .frame(width: totalWidth / CGFloat(thumbnails.count), height: geo.size.height)
                                .clipped()
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("trimTimeline"))
                        .onChanged { value in
                            let ratio = min(max(0, value.location.x / totalWidth), 1)
                            let target = min(max(trimStart, Double(ratio) * safeDuration), trimEnd)
                            onScrub(target, false)
                        }
                        .onEnded { value in
                            let fraction = min(max(0, value.location.x / totalWidth), 1)
                            onScrub(min(max(trimStart, Double(fraction) * safeDuration), trimEnd), true)
                        }
                )

                // Dimmed excluded left curtain
                if startX > 0 {
                    Rectangle()
                        .fill(Color.black.opacity(0.58))
                        .frame(width: startX, height: geo.size.height)
                        .allowsHitTesting(false)
                }

                // Dimmed excluded right curtain
                if endX < totalWidth {
                    Rectangle()
                        .fill(Color.black.opacity(0.58))
                        .frame(width: max(0, totalWidth - endX), height: geo.size.height)
                        .offset(x: endX)
                        .allowsHitTesting(false)
                }

                // Golden selection frame (QuickTime-inspired)
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(trimAccent, lineWidth: 2.5)
                    .frame(width: selectedWidth, height: geo.size.height)
                    .offset(x: startX)
                    .allowsHitTesting(false)

                // Live playhead indicator
                VStack(spacing: 0) {
                    Capsule()
                        .fill(Color.white)
                        .frame(width: 6, height: 6)
                    Rectangle()
                        .fill(Color.white)
                        .frame(width: 2, height: geo.size.height - 4)
                }
                .shadow(color: .black.opacity(0.65), radius: 1.5)
                .offset(x: max(1, min(totalWidth - 5, playheadX - 3)))
                .allowsHitTesting(false)

                // Left drag handle
                trimHandle(isLeft: true)
                    .offset(x: max(0, min(startX, totalWidth - handleWidth * 2)))
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("trimTimeline"))
                            .onChanged { value in
                                let ratio = min(max(0, value.location.x / totalWidth), 1)
                                let proposed = Double(ratio) * safeDuration
                                let clamped = min(max(0, proposed), max(0, trimEnd - minSegment))
                                trimStart = clamped
                                onScrub(clamped, false)
                            }
                            .onEnded { _ in onScrub(trimStart, true) }
                    )

                // Right drag handle
                trimHandle(isLeft: false)
                    .offset(x: max(handleWidth, min(endX - handleWidth, totalWidth - handleWidth)))
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("trimTimeline"))
                            .onChanged { value in
                                let ratio = min(max(0, value.location.x / totalWidth), 1)
                                let proposed = Double(ratio) * safeDuration
                                let clamped = max(min(safeDuration, proposed), min(safeDuration, trimStart + minSegment))
                                trimEnd = clamped
                                onScrub(clamped, false)
                            }
                            .onEnded { _ in onScrub(trimEnd, true) }
                    )
            }
            .coordinateSpace(name: "trimTimeline")
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(.primary.opacity(0.14), lineWidth: 0.75)
                    .allowsHitTesting(false)
            )
        }
        .frame(height: 58)
    }

    private func trimHandle(isLeft: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(trimAccent)
            Image(systemName: isLeft ? "chevron.compact.left" : "chevron.compact.right")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color.black.opacity(0.75))
        }
        .frame(width: handleWidth, height: 58)
        .contentShape(Rectangle().inset(by: -6))
        .help(isLeft ? "拖动调整剪辑起点" : "拖动调整剪辑终点")
    }
}

// MARK: - Review & Recording Panel View

private struct ShortRecordingPanelView: View {
    @ObservedObject var controller: ShortRecordingController
    let onClose: () -> Void

    @State private var trimStart: Double = 0
    @State private var trimEnd: Double = 1
    @State private var currentTime: Double = 0
    @State private var exportStatus: String?
    @State private var savedURL: URL?
    @State private var isExporting = false
    @State private var confirmDiscard = false
    @State private var player: AVPlayer?
    @State private var thumbnails: [NSImage] = []
    @State private var loadedAssetID: UUID?
    @State private var segmentEndObserver: Any?
    @State private var periodicTimeObserver: Any?
    @State private var scrubber = RecordingScrubber()
    @State private var thumbnailsTask: Task<Void, Never>?
    @State private var scrubbing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch controller.state {
            case .idle, .selecting:
                HStack(spacing: 10) {
                    Image(systemName: "record.circle")
                        .font(.title3).foregroundStyle(FeatureTint.recording)
                    Text("框选单屏区域开始录制视频（最长 60 秒）")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .padding(.top, 14)
            case .preparing:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在启动录制…").font(.callout)
                }
                .padding(.top, 14)
            case .recording:
                HStack(spacing: 12) {
                    Circle()
                        .fill(FeatureTint.recording)
                        .frame(width: 10, height: 10)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(formatClock(controller.elapsedSeconds) + " / 01:00")
                            .font(.system(size: 16, weight: .semibold, design: .monospaced))
                        Text("正在录制红框内区域")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        controller.stop(reason: .userRequested)
                    } label: {
                        Label("停止", systemImage: "stop.fill")
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(FeatureTint.recording)
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.top, 14)
            case .finalizing:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在生成视频…").font(.callout)
                }
                .padding(.top, 14)
            case .review(let assetID, let url, let duration):
                reviewContent(assetID: assetID, url: url, duration: max(0.3, duration))
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 16)
        .padding(.top, 8)
        .onDisappear {
            teardownPlayer()
        }
    }

    @ViewBuilder
    private func reviewContent(assetID: UUID, url: URL, duration: TimeInterval) -> some View {
        let clampedEnd = min(trimEnd, duration)
        let keptDuration = max(0.3, clampedEnd - trimStart)

        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(alignment: .center, spacing: 10) {
                SymbolTile(symbol: "scissors", tint: FeatureTint.device, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text("剪辑与保存视频").font(.system(size: 15, weight: .semibold))
                    Text(String(format: "总长 %.1fs · 当前保留 %.1fs（%.1fs → %.1fs）",
                                duration, keptDuration, trimStart, clampedEnd))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Label("拖出 MP4", systemImage: "hand.draw")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.quaternary, in: Capsule())
                    .onDrag { dragClip(url: url, range: trimStart...clampedEnd) }
                    .help("拖出当前裁剪范围的 MP4")
            }
            .padding(.top, 14)

            // Video Player in clean dark cinema frame
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.black)
                if let player {
                    RecordingPlayerPreview(player: player)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    ProgressView("加载预览…").tint(.white)
                }
            }
            .frame(height: 244)
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.primary.opacity(0.14), lineWidth: 1)
            )

            // Filmstrip Timeline
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("拖动金色手柄裁剪起止点，点击胶片定位预览")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(formatClock(currentTime))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                VideoTrimTimelineBar(
                    duration: duration,
                    thumbnails: thumbnails,
                    currentTime: currentTime,
                    trimStart: $trimStart,
                    trimEnd: $trimEnd,
                    onScrub: { seconds, final in
                        if !scrubbing { player?.pause() }
                        scrubbing = !final
                        currentTime = seconds
                        scrubber.move(to: seconds, final: final)
                    }
                )
            }

            if let msg = exportStatus ?? controller.statusMessage, !msg.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: savedURL != nil ? "checkmark.circle.fill" : "info.circle")
                        .foregroundStyle(savedURL != nil ? Color.green : Color.secondary)
                    Text(msg).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if let savedURL {
                        Button("在 Finder 中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([savedURL])
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                }
            }

            // Action Bar
            HStack(spacing: 8) {
                Button {
                    playTrimmedSegment(duration: duration)
                } label: {
                    Label("预览剪辑段", systemImage: "play.fill")
                }
                .keyboardShortcut(.space, modifiers: [])

                Button("重置") {
                    trimStart = 0
                    trimEnd = duration
                    currentTime = 0
                    scrubber.move(to: 0, final: true)
                }
                .disabled(trimStart <= 0.05 && trimEnd >= duration - 0.05)

                Spacer()

                Button("丢弃片段") { confirmDiscard = true }
                    .confirmationDialog("丢弃本次录制和裁剪草稿？", isPresented: $confirmDiscard) {
                        Button("丢弃片段", role: .destructive) {
                            teardownPlayer()
                            controller.dismissReview(deleteSource: true)
                            onClose()
                        }
                        Button("取消", role: .cancel) {}
                    }
                .disabled(isExporting)

                Button("稍后剪辑") {
                    teardownPlayer()
                    onClose()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isExporting)

                Button {
                    saveVideo(sourceURL: url, duration: duration)
                } label: {
                    if isExporting {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("保存 MP4…", systemImage: "square.and.arrow.down")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(FeatureTint.recording)
                .disabled(isExporting)
            }
        }
        .disabled(isExporting)
        .xtoolsOnChange(of: trimStart) { _, current in
            if controller.draft?.start != current { savedURL = nil; exportStatus = nil }
        }
        .xtoolsOnChange(of: trimEnd) { _, current in
            if controller.draft?.end != current { savedURL = nil; exportStatus = nil }
        }
        .onAppear {
            prepareReviewIfNeeded(assetID: assetID, url: url, duration: duration)
        }
        .xtoolsOnChange(of: assetID) { _, newID in
            prepareReviewIfNeeded(assetID: newID, url: url, duration: duration)
        }
    }

    private func formatClock(_ seconds: TimeInterval) -> String {
        let clamped = max(0, seconds)
        let mins = Int(clamped) / 60
        let secs = Int(clamped) % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    private func prepareReviewIfNeeded(assetID: UUID, url: URL, duration: TimeInterval) {
        guard loadedAssetID != assetID else { return }
        teardownPlayer()
        loadedAssetID = assetID
        let draft = controller.draft.flatMap { $0.assetID == assetID ? $0 : nil }
        trimStart = draft?.start ?? 0
        trimEnd = draft?.end ?? duration
        savedURL = draft?.savedURL
        exportStatus = savedURL.map { "已保存到 " + $0.lastPathComponent }
        thumbnails = []

        let avPlayer = AVPlayer(url: url)
        self.player = avPlayer
        scrubber.seek = { [weak avPlayer] seconds, final, done in
            guard let avPlayer else { done(); return }
            let tolerance = final ? CMTime.zero : CMTime(value: 1, timescale: 30)
            let target = CMTime(seconds: seconds, preferredTimescale: 600)
            avPlayer.seek(to: target, toleranceBefore: tolerance, toleranceAfter: tolerance) { _ in
                Task { @MainActor in done() }
            }
        }
        currentTime = draft?.position ?? 0
        if currentTime > 0 { scrubber.move(to: currentTime, final: true) }
        periodicTimeObserver = avPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
            queue: .main
        ) { time in
            let sec = CMTimeGetSeconds(time)
            Task { @MainActor in
                guard sec.isFinite, sec >= 0, assetID == loadedAssetID, !scrubbing, !scrubber.active,
                      player?.rate != 0 else { return }
                currentTime = sec
            }
        }

        thumbnailsTask = Task {
            let frames = await Self.extractThumbnails(url: url, duration: duration, count: 10)
            await MainActor.run {
                if !Task.isCancelled, self.loadedAssetID == assetID {
                    self.thumbnails = frames
                }
            }
        }
    }

    private func playTrimmedSegment(duration: TimeInterval) {
        guard let player else { return }
        scrubber.reset()
        player.currentItem?.cancelPendingSeeks()
        if let obs = segmentEndObserver {
            player.removeTimeObserver(obs)
            segmentEndObserver = nil
        }
        let start = CMTime(seconds: trimStart, preferredTimescale: 600)
        let end = CMTime(seconds: min(trimEnd, duration), preferredTimescale: 600)
        segmentEndObserver = player.addBoundaryTimeObserver(forTimes: [NSValue(time: end)], queue: .main) { [weak player] in
            player?.pause()
        }
        player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero) { [weak player] finished in
            if finished { player?.play() }
        }
    }

    private func teardownPlayer() {
        if let id = loadedAssetID {
            controller.saveDraft(.init(assetID: id, start: trimStart, end: trimEnd, position: currentTime, savedURL: savedURL))
        }
        thumbnailsTask?.cancel()
        thumbnailsTask = nil
        thumbnails = []
        scrubber.reset()
        scrubber.seek = nil
        scrubbing = false
        player?.currentItem?.cancelPendingSeeks()
        if let obs = segmentEndObserver, let player {
            player.removeTimeObserver(obs)
        }
        if let pObs = periodicTimeObserver, let player {
            player.removeTimeObserver(pObs)
        }
        segmentEndObserver = nil
        periodicTimeObserver = nil
        player?.pause()
        player = nil
        loadedAssetID = nil
    }

    private func dragClip(url: URL, range: ClosedRange<TimeInterval>) -> NSItemProvider {
        let item = NSItemProvider()
        item.suggestedName = "XTools-Recording.mp4"
        do {
            // A private clone lets the receiver finish even after this review is discarded.
            let source = try RecordingFileLease(sourceURL: url, suggestedName: "source.mp4")
            source.finish(accepted: true)
            item.registerFileRepresentation(forTypeIdentifier: UTType.mpeg4Movie.identifier, fileOptions: [],
                                            visibility: .all) { completion in
                let progress = Progress(totalUnitCount: 1)
                let task = Task {
                    do {
                        let output = source.directory.appendingPathComponent("XTools-\(UUID().uuidString.prefix(8)).mp4")
                        try Task.checkCancellation()
                        _ = try await ShortRecordingOutput.exportTrimmed(source.url, range: range, to: output)
                        try Task.checkCancellation()
                        progress.completedUnitCount = 1
                        completion(output, false, nil)
                    } catch { completion(nil, false, error) }
                }
                progress.cancellationHandler = { task.cancel() }
                return progress
            }
        } catch { exportStatus = error.localizedDescription }
        return item
    }

    private func saveVideo(sourceURL: URL, duration: TimeInterval) {
        let panel = NSSavePanel()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        panel.nameFieldStringValue = "XTools \(formatter.string(from: Date())).mp4"
        panel.allowedContentTypes = [.mpeg4Movie]
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let start = trimStart
        let end = min(max(trimEnd, start + 0.3), duration)
        guard let id = loadedAssetID, controller.beginExport(assetID: id) else { return }
        isExporting = true
        savedURL = nil
        exportStatus = "正在导出剪辑后的 MP4…"
        Task {
            defer { controller.endExport() }
            do {
                _ = try await ShortRecordingOutput.exportTrimmed(sourceURL, range: start...end, to: dest)
                await MainActor.run {
                    isExporting = false
                    savedURL = dest
                    exportStatus = "已保存到 \(dest.lastPathComponent)"
                }
            } catch {
                await MainActor.run {
                    isExporting = false
                    exportStatus = error.localizedDescription
                }
            }
        }
    }

    private static func extractThumbnails(url: URL, duration: TimeInterval, count: Int) async -> [NSImage] {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 120)
        var results: [NSImage] = []
        let safeDur = max(0.2, duration)
        for i in 0..<count {
            guard !Task.isCancelled else { generator.cancelAllCGImageGeneration(); break }
            let t = safeDur * (Double(i) + 0.5) / Double(count)
            let cm = CMTime(seconds: t, preferredTimescale: 600)
            if let cg = try? await generator.image(at: cm).image {
                results.append(NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
            }
        }
        return results
    }
}
