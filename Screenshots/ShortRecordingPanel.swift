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

        let strokeWidth: CGFloat = 3.0
        let borderRect = bounds.insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2)
        let path = NSBezierPath(roundedRect: borderRect, xRadius: 4, yRadius: 4)
        path.lineWidth = strokeWidth

        // Subtle outer contrast halo so the border stands out on both light and dark content
        NSColor.black.withAlphaComponent(0.35).setStroke()
        path.lineWidth = strokeWidth + 1.5
        path.stroke()

        // Crisp recording red frame with subtle dash
        NSColor.systemRed.withAlphaComponent(0.95).setStroke()
        path.lineWidth = strokeWidth
        let dashes: [CGFloat] = [8, 4]
        path.setLineDash(dashes, count: dashes.count, phase: 0)
        path.stroke()
    }
}

@MainActor
final class ShortRecordingBorderOverlay {
    private var window: NSPanel?

    func show(around rect: CGRect) {
        guard NSApp.activationPolicy() != .prohibited else { return }
        let frame = rect.standardized.insetBy(dx: -4, dy: -4)
        guard frame.width > 8, frame.height > 8 else { return }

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
                contentRect: NSRect(x: 0, y: 0, width: 380, height: 116),
                styleMask: [.titled, .closable, .utilityWindow],
                backing: .buffered,
                defer: false
            )
            p.title = "区域录制视频"
            p.level = .floating
            p.isReleasedWhenClosed = false
            p.hidesOnDeactivate = false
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
        }
        if NSApp.activationPolicy() != .prohibited {
            NSApp.activate(ignoringOtherApps: true)
            panel?.makeKeyAndOrderFront(nil)
        }
    }

    private func resizePanel(for state: ShortRecordingState) {
        guard let panel else { return }
        let targetSize: NSSize
        switch state {
        case .review:
            targetSize = NSSize(width: 540, height: 450)
        case .recording, .preparing, .finalizing:
            targetSize = NSSize(width: 380, height: 116)
        case .idle, .selecting:
            targetSize = NSSize(width: 380, height: 116)
        }
        if abs(panel.frame.width - targetSize.width) > 4 || abs(panel.frame.height - targetSize.height) > 4 {
            let old = panel.frame
            let newOrigin = NSPoint(
                x: old.midX - targetSize.width / 2,
                y: old.midY - targetSize.height / 2
            )
            panel.setFrame(NSRect(origin: newOrigin, size: targetSize), display: true, animate: true)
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
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}

// MARK: - Drag-to-Trim Filmstrip Timeline

private struct VideoTrimTimelineBar: View {
    let duration: TimeInterval
    let thumbnails: [NSImage]
    let currentTime: Double
    @Binding var trimStart: Double
    @Binding var trimEnd: Double
    let onScrub: (Double) -> Void

    private let minSegment: Double = 0.3
    private let handleWidth: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let totalWidth = max(1, geo.size.width)
            let safeDuration = max(minSegment, duration)
            let startX = CGFloat(min(max(0, trimStart / safeDuration), 1)) * totalWidth
            let endX = CGFloat(min(max(0, trimEnd / safeDuration), 1)) * totalWidth
            let playheadX = CGFloat(min(max(0, currentTime / safeDuration), 1)) * totalWidth
            let selectedWidth = max(handleWidth * 2, endX - startX)

            ZStack(alignment: .leading) {
                // Filmstrip background (tap or drag inside to scrub playhead)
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
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("trimTimeline"))
                        .onChanged { value in
                            let ratio = min(max(0, value.location.x / totalWidth), 1)
                            let target = min(max(trimStart, Double(ratio) * safeDuration), trimEnd)
                            onScrub(target)
                        }
                )

                // Dimmed excluded left area
                if startX > 0 {
                    Rectangle()
                        .fill(Color.black.opacity(0.55))
                        .frame(width: startX, height: geo.size.height)
                        .allowsHitTesting(false)
                }

                // Dimmed excluded right area
                if endX < totalWidth {
                    Rectangle()
                        .fill(Color.black.opacity(0.55))
                        .frame(width: max(0, totalWidth - endX), height: geo.size.height)
                        .offset(x: endX)
                        .allowsHitTesting(false)
                }

                // Highlighted selection frame
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(Color.accentColor, lineWidth: 2.5)
                    .frame(width: selectedWidth, height: geo.size.height)
                    .offset(x: startX)
                    .allowsHitTesting(false)

                // Live playhead indicator
                Rectangle()
                    .fill(Color.white)
                    .frame(width: 2, height: geo.size.height + 4)
                    .shadow(color: .black.opacity(0.6), radius: 1)
                    .offset(x: max(1, min(totalWidth - 2, playheadX)))
                    .allowsHitTesting(false)

                // Left drag handle (uses named parent coordinateSpace for smooth 1:1 tracking)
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
            .clipShape(RoundedRectangle(cornerRadius: 7))
        }
        .frame(height: 56)
    }

    private func trimHandle(isLeft: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5)
                .fill(Color.accentColor)
            RoundedRectangle(cornerRadius: 1)
                .fill(Color.white.opacity(0.95))
                .frame(width: 2.5, height: 18)
        }
        .frame(width: handleWidth, height: 52)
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
    @State private var isExporting = false
    @State private var player: AVPlayer?
    @State private var thumbnails: [NSImage] = []
    @State private var loadedAssetID: UUID?
    @State private var segmentEndObserver: Any?
    @State private var periodicTimeObserver: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch controller.state {
            case .idle, .selecting:
                Text("准备框选单屏录制区域（最长 60 秒，无声 MP4）。")
                    .font(.callout).foregroundStyle(.secondary)
            case .preparing:
                ProgressView("正在准备录制会话…")
            case .recording:
                HStack(spacing: 10) {
                    Circle().fill(Color.red).frame(width: 10, height: 10)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(format: "正在录制 · %.1f / 60.0 秒", controller.elapsedSeconds))
                            .font(.system(.headline, design: .monospaced))
                        Text("屏幕红框内为录制区域，停止后可拖拽剪辑")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("停止录制") { controller.stop(reason: .userRequested) }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .keyboardShortcut(.defaultAction)
                }
            case .finalizing:
                ProgressView("正在收尾写入 MP4…")
            case .review(let assetID, let url, let duration):
                reviewContent(assetID: assetID, url: url, duration: max(0.3, duration))
            }
            if let msg = exportStatus ?? controller.statusMessage {
                Text(msg).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .onDisappear {
            teardownPlayer()
        }
    }

    @ViewBuilder
    private func reviewContent(assetID: UUID, url: URL, duration: TimeInterval) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(String(format: "录制完成 · 总长 %.1fs", duration)).font(.headline)
                Spacer()
                Text(String(format: "保留 %.1fs（%.1fs → %.1fs）",
                            max(0.3, min(trimEnd, duration) - trimStart),
                            trimStart,
                            min(trimEnd, duration)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let player {
                RecordingPlayerPreview(player: player)
                    .frame(height: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.12)))
            } else {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.black.opacity(0.85))
                    .frame(height: 220)
                    .overlay(ProgressView("加载视频预览…"))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("拖动左右蓝色手柄裁剪起止位置，点击胶片可定位预览")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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

            HStack(spacing: 10) {
                Button {
                    playTrimmedSegment(duration: duration)
                } label: {
                    Label("预览剪辑段", systemImage: "play.fill")
                }
                Button("重置区间") {
                    trimStart = 0
                    trimEnd = duration
                    player?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                }
                .disabled(trimStart <= 0.05 && trimEnd >= duration - 0.05)

                Spacer()

                Button("关闭") {
                    teardownPlayer()
                    controller.dismissReview(deleteSource: true)
                    onClose()
                }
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

    private func prepareReviewIfNeeded(assetID: UUID, url: URL, duration: TimeInterval) {
        guard loadedAssetID != assetID else { return }
        teardownPlayer()
        loadedAssetID = assetID
        trimStart = 0
        trimEnd = duration
        exportStatus = nil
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
            let frames = await Self.extractThumbnails(url: url, duration: duration, count: 8)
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
        panel.nameFieldStringValue = "XTools-Recording.mp4"
        panel.allowedContentTypes = [.mpeg4Movie]
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let start = trimStart
        let end = min(max(trimEnd, start + 0.3), duration)
        isExporting = true
        exportStatus = "正在导出剪辑后的 MP4…"
        Task {
            do {
                _ = try await ShortRecordingOutput.exportTrimmed(sourceURL, range: start...end, to: dest)
                await MainActor.run {
                    isExporting = false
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
