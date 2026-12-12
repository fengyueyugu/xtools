import AppKit

struct VerticalCapture {
    enum Match: Equatable { case added(Int), unchanged, uncertain }
    static let maxPixels = 32_000_000
    private var sections: [CGImage]
    private var previous: Fingerprint
    private var history: [Fingerprint] = []
    var lastStripHeight: Int { sections.last?.height ?? 0 }
    var remainingRows: Int { Self.maxPixels / width - height }
    var remainingSegments: Int { 24 - count }
    var overlap: Int? { count > 1 ? previous.height - (sections.last?.height ?? 0) : nil }

    mutating func undoLast() {
        guard let snapshot = history.popLast() else { return }
        height -= sections.removeLast().height
        previous = snapshot
    }
    let width: Int
    private(set) var height: Int
    var count: Int { sections.count }

    init(_ first: CGImage) throws {
        guard first.width >= 32, first.height >= 32 else { throw ScrollAreaError.small }
        guard first.width <= Self.maxPixels / first.height else { throw AreaCaptureError.largeImage }
        previous = try Fingerprint(first)
        width = first.width
        height = first.height
        sections = [first]
    }

    mutating func append(_ image: CGImage) throws -> Match {
        guard image.width == width, image.height == previous.height else { throw AreaCaptureError.displayChanged }
        let next = try Fingerprint(image)
        if next.pixels == previous.pixels { return .unchanged }
        guard let offset = previous.shift(to: next) else { return .uncertain }
        guard sections.count < 24, height + offset <= Self.maxPixels / width else { throw AreaCaptureError.largeImage }
        guard let bottom = image.cropping(to: CGRect(x: 0, y: image.height - offset, width: width, height: offset)) else {
            throw AreaCaptureError.image
        }
        // Copy the strip into its own buffer so retained strips do not keep entire source frames alive.
        let strip = try CaptureRaster.context(width: width, height: offset)
        strip.draw(bottom, in: CGRect(x: 0, y: 0, width: width, height: offset))
        guard let section = strip.makeImage() else { throw AreaCaptureError.image }
        history.append(previous)
        sections.append(section)
        previous = next
        height += offset
        return .added(offset)
    }

    func image(maxSide: Int? = nil) throws -> CGImage {
        let scale = min(1, Double(maxSide ?? max(width, height)) / Double(max(width, height)))
        let w = max(1, Int((Double(width) * scale).rounded()))
        let h = max(1, Int((Double(height) * scale).rounded()))
        let ctx = try CaptureRaster.context(width: w, height: h)
        ctx.interpolationQuality = scale == 1 ? .none : .high
        var top = height
        for section in sections {
            let bottom = top - section.height
            let y0 = (Double(bottom) * scale).rounded(), y1 = (Double(top) * scale).rounded()
            if y1 > y0 { ctx.draw(section, in: CGRect(x: 0, y: y0, width: Double(w), height: y1 - y0)) }
            top = bottom
        }
        guard let composite = ctx.makeImage() else { throw AreaCaptureError.image }
        return composite
    }

    private struct Fingerprint {
        static let samples = 40
        let height: Int
        let pixels: [UInt8]

        init(_ image: CGImage) throws {
            let width = Self.samples
            height = image.height
            guard let ctx = CGContext(data: nil, width: width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue),
                  let data = ctx.data else { throw AreaCaptureError.image }
            ctx.setFillColor(gray: 1, alpha: 1)
            let rect = CGRect(x: 0, y: 0, width: width, height: image.height)
            ctx.fill(rect)
            ctx.interpolationQuality = .low
            ctx.draw(image, in: rect)
            pixels = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * image.height))
        }

        func shift(to next: Self) -> Int? {
            var candidates: [(offset: Int, error: Double)] = []
            let limit = height * 2 / 3
            guard limit >= 4 else { return nil }
            for offset in -limit...limit {
                let overlap = height - abs(offset)
                let previousStart = max(0, offset)
                let nextStart = max(0, -offset)
                // Leave a margin near the edges so a small persistent top bar is not mistaken for new content.
                let margin = min(height / 7, overlap / 4)
                let end = overlap - margin
                let step = max(1, (end - margin) / 28)
                var difference = 0
                var samples = 0
                for row in stride(from: margin, to: end, by: step) {
                    let left = (row + previousStart) * Self.samples
                    let right = (row + nextStart) * Self.samples
                    for column in 0..<Self.samples {
                        difference += abs(Int(pixels[left + column]) - Int(next.pixels[right + column]))
                    }
                    samples += Self.samples
                }
                if samples > 0 { candidates.append((offset, Double(difference) / Double(samples))) }
            }
            guard let best = candidates.min(by: { $0.error < $1.error }), best.offset >= 4, best.error <= 6 else { return nil }
            let alternative = candidates.lazy.filter { abs($0.offset - best.offset) >= 5 }.map(\.error).min()
            guard let alternative, alternative - best.error >= 1.25 else { return nil }
            return best.offset
        }
    }
}

enum ScrollAreaError: LocalizedError {
    case small, acrossDisplays
    var errorDescription: String? {
        switch self {
        case .small: return "请框选更大的滚动区域。"
        case .acrossDisplays: return "请在同一块屏幕上框选滚动区域。"
        }
    }
}

@MainActor final class ScrollingCaptureSession: NSObject {
    private let region: CaptureRegion
    private let snapshot: (CGRect) async throws -> CGImage
    private let deliver: (CGImage, CaptureDestination) async throws -> Void
    private var capture: VerticalCapture
    private var panel: NSPanel?
    private var completion: CheckedContinuation<Void, Error>?
    private var work: Task<Void, Never>?
    private let state = NSTextField(wrappingLabelWithString: "")
    private let preview = NSImageView()
    private var nextButton: NSButton?
    private var undoButton: NSButton?
    private let seam = NSBox()
    private var previewTask: Task<Void, Never>?
    private var outputButtons: [NSButton] = []

    init(first: CGImage, region: CaptureRegion, snapshot: @escaping (CGRect) async throws -> CGImage,
         deliver: @escaping (CGImage, CaptureDestination) async throws -> Void) throws {
        capture = try VerticalCapture(first)
        self.region = region
        self.snapshot = snapshot
        self.deliver = deliver
        super.init()
    }

    func run() async throws {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { continuation in
            completion = continuation
            NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
                                                   name: NSApplication.didChangeScreenParametersNotification, object: nil)
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(cancel),
                                                               name: NSWorkspace.willSleepNotification, object: nil)
            show()
        }
    }

    @objc func cancel() { finish(.failure(CancellationError())) }
    @objc private func screenChanged() { finish(.failure(AreaCaptureError.displayChanged)) }

    private func finish(_ result: Result<Void, Error>) {
        guard let completion else { return }
        self.completion = nil
        previewTask?.cancel()
        work?.cancel()
        work = nil
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        panel?.close()
        panel = nil
        completion.resume(with: result)
    }

    @objc private func next() {
        guard work == nil else { return }
        guard let rect = region.rect(for: CaptureDisplay.current) else { screenChanged(); return }
        setWorking(true)
        state.stringValue = "正在核对重叠区域…"
        work = Task { [weak self, snapshot] in
            do {
                let image = try await snapshot(rect)
                guard let self, !Task.isCancelled, self.completion != nil else { return }
                let (nextCapture, match) = try await CaptureWorker.shared.run { [base = self.capture] in
                    var next = base
                    let status = try next.append(image)
                    return (next, status)
                }
                guard !Task.isCancelled, self.completion != nil else { return }
                self.capture = nextCapture
                switch match {
                case .added: self.refresh()
                case .unchanged: self.state.stringValue = "画面没变，请向下滚动一小段。"
                case .uncertain: self.state.stringValue = "这段未拼接。请滚回与上段重叠的位置，再向下滚动一小段。"
                }
                self.work = nil
                self.setWorking(false)
            } catch {
                guard let self, !Task.isCancelled else { return }
                if case AreaCaptureError.largeImage = error { self.state.stringValue = "已达上限，请先保存当前分段，再继续截取。" }
                else { self.state.stringValue = error.localizedDescription }
                self.work = nil
                self.setWorking(false)
            }
        }
    }

    @objc private func copyComposite() { output(.clipboard) }
    @objc private func saveComposite() { output(.file) }
    @objc private func pinComposite() { output(.pin) }
    @objc private func stageComposite() { output(.shelf) }

    private func output(_ destination: CaptureDestination) {
        guard work == nil else { return }
        setWorking(true)
        state.stringValue = "正在合成长图，可取消…"
        work = Task { [weak self, capture] in
            do {
                let output = try await CaptureWorker.shared.run { try capture.image() }
                guard let self, !Task.isCancelled, self.completion != nil else { return }
                try await self.deliver(output, destination)
                self.finish(.success(()))
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.state.stringValue = error.localizedDescription
                self.work = nil
                self.setWorking(false)
            }
        }
    }

    @objc private func undo() {
        guard work == nil else { return }
        capture.undoLast()
        setWorking(false)
        refresh()
    }

    private func refresh() {
        let hint = capture.overlap.map { " · 重叠 \($0) px" } ?? ""
        let space = capture.remainingSegments == 0 || capture.remainingRows == 0
            ? "请保存当前分段" : "余 \(capture.remainingSegments) 段，最多再拼 \(capture.remainingRows) px"
        state.stringValue = "\(capture.count) 段 · \(capture.width) × \(capture.height)\(hint)\n\(space)"
        undoButton?.isEnabled = capture.count > 1
        previewTask?.cancel()
        seam.isHidden = true
        previewTask = Task { [weak self, capture] in
            guard let bitmap = try? await CaptureWorker.shared.run({ try capture.image(maxSide: 420) }),
                  !Task.isCancelled, let self else { return }
            preview.image = NSImage(cgImage: bitmap, size: .zero)
            if let overlap = capture.overlap {
                let scale = min(preview.bounds.width / CGFloat(capture.width), preview.bounds.height / CGFloat(capture.height))
                let size = CGSize(width: scale * CGFloat(capture.width), height: scale * CGFloat(capture.height))
                let y = preview.frame.midY - size.height / 2 + scale * CGFloat(capture.lastStripHeight)
                seam.frame = NSRect(x: preview.frame.midX - size.width / 2, y: y,
                                    width: size.width, height: max(1, scale * CGFloat(overlap)))
                seam.isHidden = false
            }
        }
    }

    private func setWorking(_ busy: Bool) {
        undoButton?.isEnabled = !busy && capture.count > 1
        nextButton?.isEnabled = !busy && capture.remainingSegments > 0 && capture.remainingRows > 0
        outputButtons.forEach { $0.isEnabled = !busy }
    }

    private func show() {
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 278, height: 353),
                            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "滚动长截图"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 278, height: 353))
        let guide = NSTextField(wrappingLabelWithString: "手动向下滚动，每次保留至少三分之一重叠。框选时避开固定底栏。")
        guide.font = .systemFont(ofSize: 12)
        guide.textColor = .secondaryLabelColor
        guide.frame = CGRect(x: 14, y: 255, width: 250, height: 46)
        view.addSubview(guide)
        preview.frame = CGRect(x: 14, y: 105, width: 250, height: 140)
        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.setAccessibilityLabel("长截图拼接预览")
        view.addSubview(preview)
        seam.boxType = .custom
        seam.borderWidth = 0
        seam.fillColor = NSColor.systemTeal.withAlphaComponent(0.33)
        view.addSubview(seam)
        let undo = NSButton(title: "撤回", target: self, action: #selector(undo))
        undo.bezelStyle = .rounded
        undo.controlSize = .small
        undo.frame = NSRect(x: 208, y: 65, width: 62, height: 26)
        undo.toolTip = "撤回最后一段"
        undoButton = undo
        view.addSubview(undo)
        state.frame = CGRect(x: 14, y: 51, width: 191, height: 49)
        state.font = .systemFont(ofSize: 12, weight: .medium)
        view.addSubview(state)
        for subview in view.subviews { subview.frame.origin.y += 38 }
        let actions: [(String, Selector, CGFloat, CGFloat, CGFloat)] = [
            ("采集下一段", #selector(next), 10, 146, 52), ("取消", #selector(cancel), 160, 108, 52),
            ("保存", #selector(saveComposite), 10, 58, 14), ("钉图", #selector(pinComposite), 68, 58, 14),
            ("暂存架", #selector(stageComposite), 126, 77, 14), ("复制", #selector(copyComposite), 203, 65, 14)
        ]
        for (name, action, x, width, y) in actions {
            let button = NSButton(title: name, target: self, action: action)
            button.bezelStyle = .rounded
            button.frame = CGRect(x: x, y: y, width: width, height: 32)
            view.addSubview(button)
            if action == #selector(next) { nextButton = button }
            if y == 14 { outputButtons.append(button) }
        }
        panel.contentView = view
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: region.rect.midX, y: region.rect.midY)) })
            ?? NSScreen.main {
            let visible = screen.visibleFrame
            let x = region.rect.midX > visible.midX ? visible.minX + 12 : visible.maxX - panel.frame.width - 12
            panel.setFrameOrigin(CGPoint(x: x, y: visible.minY + 24))
        }
        self.panel = panel
        refresh()
        panel.orderFrontRegardless()
    }
}
