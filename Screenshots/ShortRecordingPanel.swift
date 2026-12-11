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
                panel.setFrame(NSRect(origin: origin, size: targetSize), display: true, animate: true)
            } else {
                let old = panel.frame
                let origin = NSPoint(x: old.midX - targetSize.width / 2, y: old.midY - targetSize.height / 2)
                panel.setFrame(NSRect(origin: origin, size: targetSize), display: true, animate: true)
            }
        }
    }

    func close() {
        borderOverlay.hide()
        panel?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        borderOverlay.hide()
        if case .recording = controller.state {
            controller.stop(reason: .userRequested)
        } else if case .review = controller.state {
            controller.dismissReview(deleteSource: true)
        }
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

private struct VideoTrimTimelineBar: View {
    let duration: TimeInterval
    let thumbnails: [NSImage]
    let currentTime: Double
    @Binding var trimStart: Double
    @Binding var trimEnd: Double
    let onScrub: (Double) -> Void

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
                            onScrub(target)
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
                                onScrub(clamped)
                            }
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
                                onScrub(clamped)
                            }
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
    @State private var player: AVPlayer?
    @State private var thumbnails: [NSImage] = []
    @State private var loadedAssetID: UUID?
    @State private var segmentEndObserver: Any?
    @State private var periodicTimeObserver: Any?
    @State private var pulse = false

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
                        .opacity(pulse ? 0.35 : 1.0)
                        .animation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: pulse)
                        .onAppear { pulse = true }
                        .onDisappear { pulse = false }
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
                SymbolTile(symbol: "scissors", tint: FeatureTint.recording, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text("剪辑与保存视频").font(.system(size: 15, weight: .semibold))
                    Text(String(format: "总长 %.1fs · 当前保留 %.1fs（%.1fs → %.1fs）",
                                duration, keptDuration, trimStart, clampedEnd))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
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
                    onScrub: { seconds in
                        currentTime = seconds
                        player?.pause()
                        let target = CMTime(seconds: seconds, preferredTimescale: 600)
                        player?.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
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
                    player?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                }
                .disabled(trimStart <= 0.05 && trimEnd >= duration - 0.05)

                Spacer()

                Button("关闭") {
                    teardownPlayer()
                    controller.dismissReview(deleteSource: true)
                    onClose()
                }
                .keyboardShortcut(.cancelAction)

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
        .onAppear {
            prepareReviewIfNeeded(assetID: assetID, url: url, duration: duration)
        }
        .onChange(of: assetID) { _, newID in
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
        trimStart = 0
        trimEnd = duration
        exportStatus = nil
        savedURL = nil
        thumbnails = []

        let avPlayer = AVPlayer(url: url)
        self.player = avPlayer
        currentTime = 0
        periodicTimeObserver = avPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
            queue: .main
        ) { time in
            let sec = CMTimeGetSeconds(time)
            if sec.isFinite && sec >= 0 {
                currentTime = sec
            }
        }

        Task {
            let frames = await Self.extractThumbnails(url: url, duration: duration, count: 10)
            await MainActor.run {
                if self.loadedAssetID == assetID {
                    self.thumbnails = frames
                }
            }
        }
    }

    private func playTrimmedSegment(duration: TimeInterval) {
        guard let player else { return }
        if let obs = segmentEndObserver {
            player.removeTimeObserver(obs)
            segmentEndObserver = nil
        }
        let start = CMTime(seconds: trimStart, preferredTimescale: 600)
        let end = CMTime(seconds: min(trimEnd, duration), preferredTimescale: 600)
        segmentEndObserver = player.addBoundaryTimeObserver(forTimes: [NSValue(time: end)], queue: .main) { [weak player] in
            player?.pause()
        }
        player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            player.play()
        }
    }

    private func teardownPlayer() {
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

    private func saveVideo(sourceURL: URL, duration: TimeInterval) {
        let panel = NSSavePanel()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        panel.nameFieldStringValue = "XTools \(formatter.string(from: Date())).mp4"
        panel.allowedContentTypes = [.mpeg4Movie]
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let start = trimStart
        let end = min(max(trimEnd, start + 0.3), duration)
        isExporting = true
        savedURL = nil
        exportStatus = "正在导出剪辑后的 MP4…"
        Task {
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
            let t = safeDur * (Double(i) + 0.5) / Double(count)
            let cm = CMTime(seconds: t, preferredTimescale: 600)
            if let cg = try? await generator.image(at: cm).image {
                results.append(NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
            }
        }
        return results
    }
}
