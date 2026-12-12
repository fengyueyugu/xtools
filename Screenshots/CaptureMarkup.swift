import AppKit
import CoreText
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

enum MarkupTool: CaseIterable, Equatable {
    case arrow, rectangle, circle, ellipse, cover, text, number

    static let borders: [Self] = [.rectangle, .circle, .ellipse]
    var isBorder: Bool { Self.borders.contains(self) }

    var borderLabel: String {
        switch self {
        case .circle: return "圆形"
        case .ellipse: return "椭圆"
        default: return "矩形"
        }
    }

    var borderGlyph: CaptureGlyph {
        switch self {
        case .circle: return .circle
        case .ellipse: return .ellipse
        default: return .rectangle
        }
    }
}

struct CaptureMark: Equatable {
    private struct CaptionLayout {
        let line: CTLine
        let frame: CGRect
        let baseline: CGPoint
    }

    let tool: MarkupTool
    let start: CGPoint
    var end: CGPoint
    var caption = ""
    var isSealed = false

    var isEditableLabel: Bool { tool == .text || tool == .number }

    func editableBounds(in bounds: CGRect) -> CGRect? {
        guard !isSealed else { return nil }
        return visibleBounds(in: bounds)
    }

    func visibleBounds(in bounds: CGRect) -> CGRect? {
        guard isVisible else { return nil }
        let region: CGRect
        if isEditableLabel {
            guard let layout = captionLayout(in: bounds) else { return nil }
            region = layout.frame
        } else if tool == .cover {
            region = CaptureGeometry.rect(between: start, and: end)
        } else { region = strokePath.boundingBoxOfPath.insetBy(dx: -2.25, dy: -2.25) }
        let visible = region.intersection(bounds)
        return visible.isEmpty ? nil : visible
    }

    func covers(_ point: CGPoint) -> Bool {
        tool == .cover && CaptureGeometry.rect(between: start, and: end).contains(point)
    }

    func isCovered(by cover: CGRect, visible region: CGRect) -> Bool {
        guard cover.intersects(region) else { return false }
        if isEditableLabel { return true }
        let ink = strokePath.copy(strokingWithWidth: 5.5, lineCap: .round, lineJoin: .round,
                                  miterLimit: 1, transform: .identity)
        return ink.intersects(CGPath(rect: cover, transform: nil))
    }

    func hitTest(_ point: CGPoint, in bounds: CGRect, tolerance: CGFloat) -> Bool {
        guard !isSealed, isVisible, bounds.contains(point) else { return false }
        if isEditableLabel { return editableBounds(in: bounds)?.contains(point) == true }
        if tool == .cover { return covers(point) }
        let path = strokePath
        guard path.boundingBoxOfPath.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { return false }
        return path.copy(strokingWithWidth: 2 * tolerance, lineCap: .round, lineJoin: .round,
                         miterLimit: 1, transform: .identity).contains(point)
    }

    func editableAnchor(in bounds: CGRect) -> CGPoint? {
        guard isEditableLabel, let layout = captionLayout(in: bounds) else { return nil }
        let plate = layout.frame
        return tool == .number ? CGPoint(x: plate.midX, y: plate.minY)
            : CGPoint(x: plate.minX, y: plate.midY)
    }

    func translated(x: CGFloat, y: CGFloat) -> Self {
        Self(tool: tool,
             start: CGPoint(x: start.x + x, y: start.y + y),
             end: CGPoint(x: end.x + x, y: end.y + y), caption: caption, isSealed: isSealed)
    }

    var isVisible: Bool {
        switch tool {
        case .arrow: return hypot(end.x - start.x, end.y - start.y) >= 4
        case .rectangle, .circle, .ellipse, .cover: return abs(end.x - start.x) >= 2 && abs(end.y - start.y) >= 2
        case .text, .number: return !caption.isEmpty
        }
    }

    /// Coordinates are in points, relative to the lower-left corner of the captured region.
    func draw(in context: CGContext, bounds: CGRect = .infinite) {
        guard isVisible else { return }
        switch tool {
        case .text, .number:
            drawCaption(in: context, bounds: bounds)
            return
        case .cover:
            context.saveGState()
            context.setShouldAntialias(false)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CaptureGeometry.rect(between: start, and: end))
            context.restoreGState()
            return
        case .rectangle, .circle, .ellipse, .arrow: break
        }
        let path = strokePath
        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for (color, width) in [(CGColor(gray: 1, alpha: 0.9), 4.5), (CGColor(srgbRed: 0.91, green: 0.16, blue: 0.13, alpha: 1), 3.0)] {
            context.setLineWidth(width); context.setStrokeColor(color)
            context.addPath(path); context.strokePath()
        }
        context.restoreGState()
    }

    private var strokePath: CGPath {
        let path = CGMutablePath()
        switch tool {
        case .rectangle: path.addRect(CaptureGeometry.rect(between: start, and: end))
        case .circle, .ellipse: path.addEllipse(in: CaptureGeometry.rect(between: start, and: end))
        case .arrow:
            let dx = end.x - start.x, dy = end.y - start.y
            let length = hypot(dx, dy)
            let headLength = min(16, length * 0.45)
            let base = CGPoint(x: end.x - headLength * dx / length, y: end.y - headLength * dy / length)
            let wing = headLength * 0.48
            path.move(to: start); path.addLine(to: end)
            path.move(to: CGPoint(x: base.x - dy / length * wing, y: base.y + dx / length * wing))
            path.addLine(to: end)
            path.addLine(to: CGPoint(x: base.x + dy / length * wing, y: base.y - dx / length * wing))
        case .cover, .text, .number: break
        }
        return path
    }

    private func captionLayout(in bounds: CGRect) -> CaptionLayout? {
        guard bounds.contains(start), !caption.isEmpty else { return nil }
        let number = tool == .number
        let attributes: [NSAttributedString.Key: Any] = [
            .font: number ? NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
                          : NSFont.systemFont(ofSize: 13, weight: .semibold),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ]
        let raw = CTLineCreateWithAttributedString(NSAttributedString(string: caption, attributes: attributes))
        let padding: CGFloat = number ? 12 : 16
        let available = max(1, bounds.width - padding)
        let line: CTLine
        if CTLineGetTypographicBounds(raw, nil, nil, nil) > available {
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
            line = CTLineCreateTruncatedLine(raw, available, .end, ellipsis) ?? ellipsis
        } else { line = raw }
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let textWidth = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let height: CGFloat = number ? 32 : 26
        let width = max(26, ceil(textWidth) + padding)
        let x = min(max(bounds.minX, start.x - (number ? width / 2 : 0)), max(bounds.minX, bounds.maxX - width))
        let y = min(max(bounds.minY, start.y - (number ? 0 : height / 2)), max(bounds.minY, bounds.maxY - height))
        let plate = CGRect(x: x, y: y, width: width, height: height)
        let textCenterY = number ? plate.minY + plate.height * 0.61 : plate.midY
        return CaptionLayout(line: line, frame: plate,
                             baseline: CGPoint(x: plate.midX - textWidth / 2, y: textCenterY - (ascent - descent) / 2))
    }

    private func drawCaption(in context: CGContext, bounds: CGRect) {
        guard let layout = captionLayout(in: bounds) else { return }
        let plate = layout.frame.insetBy(dx: 0.7, dy: 0.7)
        let outline = tool == .number ? CaptureStepBadge.outline(in: plate)
            : CGPath(roundedRect: plate, cornerWidth: 7, cornerHeight: 7, transform: nil)
        context.saveGState()
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -1), blur: 2, color: CGColor(gray: 0, alpha: 0.28))
        let fill = tool == .number
            ? CGColor(srgbRed: 0.76, green: 0.13, blue: 0.17, alpha: 1)
            : CGColor(srgbRed: 0.66, green: 0.09, blue: 0.12, alpha: 1)
        context.setFillColor(fill)
        context.addPath(outline)
        context.fillPath()
        context.restoreGState()
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.92))
        context.setLineWidth(tool == .number ? 1.35 : 0.9)
        context.addPath(outline)
        context.strokePath()
        context.textMatrix = .identity
        context.textPosition = layout.baseline
        CTLineDraw(layout.line, context)
        context.restoreGState()
    }
}

struct CaptureEditDocument {
    let image: CGImage
    let size: CGSize
    let marks: [CaptureMark]
    let shadow: Bool

    init(image: CGImage, size: CGSize, marks: [CaptureMark] = [], shadow: Bool = false) throws {
        // Future edits start from the redacted pixels. Preserve the draw order by sealing covered annotations.
        let covers = marks.filter { $0.tool == .cover && !$0.isSealed }
        self.image = try CaptureRaster.render(image: image, size: size, marks: covers)
        self.size = size
        self.shadow = shadow
        let bounds = CGRect(origin: .zero, size: size)
        var covered: [CGRect] = []
        self.marks = marks.reversed().map { original in
            var mark = original
            guard let visible = mark.visibleBounds(in: bounds) else { return mark }
            if mark.tool == .cover {
                mark.isSealed = true
                covered.append(visible)
            } else if covered.contains(where: { mark.isCovered(by: $0, visible: visible) }) {
                mark.isSealed = true
            }
            return mark
        }.reversed()
    }

    func rendered() throws -> CGImage {
        let annotated = try CaptureRaster.render(image: image, size: size, marks: marks)
        guard shadow else { return annotated }
        let scale = max(CGFloat(annotated.width) / size.width, CGFloat(annotated.height) / size.height)
        return try CaptureImageShadow.adding(to: annotated, scale: scale)
    }
}

enum CaptureStepBadge {
    static func outline(in frame: CGRect) -> CGPath {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: frame.minX + x * frame.width, y: frame.minY + y * frame.height)
        }
        let path = CGMutablePath()
        path.move(to: p(0.5, 0))
        path.addCurve(to: p(0, 0.60), control1: p(0.42, 0), control2: p(0, 0.37))
        path.addCurve(to: p(0.5, 1), control1: p(0, 0.83), control2: p(0.22, 1))
        path.addCurve(to: p(1, 0.60), control1: p(0.78, 1), control2: p(1, 0.83))
        path.addCurve(to: p(0.5, 0), control1: p(1, 0.37), control2: p(0.58, 0))
        path.closeSubpath()
        return path
    }

}

struct CaptureMarkChange {
    let index: Int
    let before: CaptureMark?
    let after: CaptureMark?

    func applying(to marks: inout [CaptureMark], forward: Bool) {
        let removed = forward ? before : after
        let inserted = forward ? after : before
        if removed != nil { marks.remove(at: index) }
        if let inserted { marks.insert(inserted, at: index) }
    }

    func translated(x: CGFloat, y: CGFloat) -> Self {
        Self(index: index, before: before?.translated(x: x, y: y), after: after?.translated(x: x, y: y))
    }
}

enum CaptureImageShadow {
    static func padding(at scale: CGFloat) -> Int { Int(ceil(24 * scale)) }

    static func apply(to context: CGContext, scale: CGFloat) {
        context.setShadow(offset: CGSize(width: 0, height: -6 * scale), blur: 10 * scale,
                          color: CGColor(gray: 0, alpha: 0.36))
    }

    static func adding(to image: CGImage, scale: CGFloat) throws -> CGImage {
        let margin = padding(at: scale)
        let colorSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        let context = try CaptureRaster.context(width: image.width + 2 * margin, height: image.height + 2 * margin,
                                                colorSpace: colorSpace)
        apply(to: context, scale: scale)
        context.draw(image, in: CGRect(x: margin, y: margin, width: image.width, height: image.height))
        guard let result = context.makeImage() else { throw AreaCaptureError.image }
        return result
    }
}

struct CaptureDisplay: Equatable {
    let id: CGDirectDisplayID
    let frame: CGRect
    let scale: CGFloat

    @MainActor static var current: [Self] {
        NSScreen.screens.compactMap { screen in
            id(of: screen).map { Self(id: $0, frame: screen.frame, scale: screen.backingScaleFactor) }
        }.sorted { $0.id < $1.id }
    }

    static func id(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    static func containingMost(of rect: CGRect, in displays: [Self]) -> CGDirectDisplayID? {
        displays.max { overlap(of: rect, on: $0.frame) < overlap(of: rect, on: $1.frame) }
            .flatMap { overlap(of: rect, on: $0.frame) > 0 ? $0.id : nil }
    }

    private static func overlap(of rect: CGRect, on frame: CGRect) -> CGFloat {
        let intersection = rect.intersection(frame)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }
}

struct CaptureRegion {
    let rect: CGRect
    let displays: [CaptureDisplay]

    func rect(for displays: [CaptureDisplay]) -> CGRect? {
        self.displays == displays && !displays.isEmpty ? rect : nil
    }
}

enum CaptureGeometry {
    enum Corner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight

        var isLeft: Bool { self == .topLeft || self == .bottomLeft }
        var isTop: Bool { self == .topLeft || self == .topRight }

        func point(in rect: CGRect) -> CGPoint {
            CGPoint(x: isLeft ? rect.minX : rect.maxX, y: isTop ? rect.maxY : rect.minY)
        }

        var cursor: NSCursor {
            if #available(macOS 15.0, *) {
                let position: NSCursor.FrameResizePosition
                switch self {
                case .topLeft: position = .topLeft
                case .topRight: position = .topRight
                case .bottomLeft: position = .bottomLeft
                case .bottomRight: position = .bottomRight
                }
                return .frameResize(position: position, directions: .all)
            }
            return .crosshair
        }
    }

    static func corner(at location: CGPoint, in rect: CGRect) -> Corner? {
        guard !rect.isEmpty else { return nil }
        let hitRadius: CGFloat = 13
        let insideX = min(9, rect.width / 3), insideY = min(9, rect.height / 3)
        let ranked: [(Corner, CGFloat)] = Corner.allCases.compactMap { corner in
            let point = corner.point(in: rect)
            let dx = location.x - point.x, dy = location.y - point.y
            guard (corner.isLeft ? dx : -dx) <= insideX, (corner.isTop ? -dy : dy) <= insideY else { return nil }
            return (corner, hypot(dx, dy))
        }
        guard let nearest = ranked.min(by: { $0.1 < $1.1 }), nearest.1 <= hitRadius else { return nil }
        return nearest.0
    }

    static func resize(_ rect: CGRect, corner: Corner, by delta: CGVector, within frames: [CGRect]) -> CGRect {
        let bounds = frames.reduce(CGRect.null) { $0.union($1) }
        guard !bounds.isNull else { return rect }
        let old = corner.point(in: rect)
        let proposed = CGPoint(x: (old.x + delta.dx).rounded(), y: (old.y + delta.dy).rounded())
        let minX = corner.isLeft ? max(bounds.minX, min(rect.maxX - 3, proposed.x)) : rect.minX
        let maxX = corner.isLeft ? rect.maxX : min(bounds.maxX, max(rect.minX + 3, proposed.x))
        let minY = corner.isTop ? rect.minY : max(bounds.minY, min(rect.maxY - 3, proposed.y))
        let maxY = corner.isTop ? min(bounds.maxY, max(rect.minY + 3, proposed.y)) : rect.maxY
        let resized = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        return frames.contains(where: { $0.intersects(resized) }) ? resized : rect
    }

    static func rect(between a: CGPoint, and b: CGPoint) -> CGRect {
        CGRect(x: min(a.x,b.x), y: min(a.y,b.y), width: abs(a.x-b.x), height: abs(a.y-b.y))
    }

    static func point(_ point: CGPoint, inside rect: CGRect) -> CGPoint {
        CGPoint(x: min(rect.maxX, max(rect.minX, point.x)), y: min(rect.maxY, max(rect.minY, point.y)))
    }

    static func circleEnd(from start: CGPoint, toward end: CGPoint, within bounds: CGRect) -> CGPoint {
        let right = end.x >= start.x, up = end.y >= start.y
        let dx = right ? bounds.maxX - start.x : start.x - bounds.minX
        let dy = up ? bounds.maxY - start.y : start.y - bounds.minY
        let side = max(0, min(max(abs(end.x - start.x), abs(end.y - start.y)), dx, dy))
        return CGPoint(x: start.x + (right ? side : -side), y: start.y + (up ? side : -side))
    }

    /// ScreenCaptureKit uses display-local top-left source coordinates, unlike NSScreen.
    static func sourceRect(_ globalRect: CGRect, screen: CGRect) -> CGRect {
        CGRect(x: globalRect.minX - screen.minX, y: screen.maxY - globalRect.maxY,
               width: globalRect.width, height: globalRect.height)
    }

    static func toolbarFrame(selection: CGRect, visible: CGRect, size: CGSize) -> CGRect {
        let gap: CGFloat = 8
        let lower = selection.minY - size.height - gap
        let preferredY = lower >= visible.minY + gap ? lower : selection.maxY + gap
        return CGRect(x: max(visible.minX + gap, min(selection.maxX - size.width, visible.maxX - gap - size.width)),
                      y: max(visible.minY + gap, min(preferredY, visible.maxY - gap - size.height)),
                      width: size.width, height: size.height)
    }

    static func nudge(_ rect: CGRect, by delta: CGVector, resizing: Bool, within frames: [CGRect]) -> CGRect? {
        let proposed = resizing
            ? CGRect(origin: rect.origin, size: CGSize(width: rect.width + delta.dx, height: rect.height + delta.dy))
            : rect.offsetBy(dx: delta.dx, dy: delta.dy)
        let bounds = frames.reduce(CGRect.null) { $0.union($1) }
        guard proposed.size.width >= 3, proposed.size.height >= 3, bounds.contains(proposed),
              frames.contains(where: { $0.intersects(proposed) }) else { return nil }
        return proposed
    }
}

struct CaptureTile {
    let rect: CGRect
    let scale: CGFloat
    let image: CGImage
}

enum AreaCaptureError: LocalizedError {
    case displayChanged, largeImage, image, permission
    var errorDescription: String? {
        switch self {
        case .displayChanged: "屏幕布局已变化，请重新框选。"
        case .largeImage: "选区像素过多，请缩小范围。"
        case .image: "未能读取选区图像，请重新框选。"
        case .permission: "请先允许 XTools 录制屏幕。"
        }
    }
}

/// Serial execution bounds simultaneous full-resolution backing stores.
/// Actor isolation preserves task cancellation across the handoff.
actor CaptureWorker {
    static let shared = CaptureWorker()

    func run<Value>(_ action: @Sendable () throws -> Value) throws -> Value {
        try Task.checkCancellation()
        return try autoreleasepool(invoking: action)
    }
}

enum CaptureRaster {
    static let maxPixels = 64_000_000

    static func context(width: Int, height: Int, colorSpace: CGColorSpace? = nil) throws -> CGContext {
        guard width > 0, height > 0, width <= maxPixels / height else { throw AreaCaptureError.largeImage }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw AreaCaptureError.image }
        return context
    }

    static func compose(tiles: [CaptureTile], in selection: CGRect) throws -> CGImage {
        guard let scale = tiles.map(\.scale).max(), !selection.isEmpty else { throw AreaCaptureError.displayChanged }
        if tiles.count == 1, tiles[0].rect == selection { return tiles[0].image }
        let width = Int((selection.width * scale).rounded()), height = Int((selection.height * scale).rounded())
        let ctx = try context(width: width, height: height)
        ctx.scaleBy(x: CGFloat(width) / selection.width, y: CGFloat(height) / selection.height)
        for tile in tiles {
            ctx.draw(tile.image, in: tile.rect.offsetBy(dx: -selection.minX, dy: -selection.minY))
        }
        guard let result = ctx.makeImage() else { throw AreaCaptureError.image }
        return result
    }

    static func render(image: CGImage, size: CGSize, marks: [CaptureMark]) throws -> CGImage {
        guard !marks.isEmpty else { return image }
        let ctx = try context(width: image.width, height: image.height)
        ctx.scaleBy(x: CGFloat(image.width) / size.width, y: CGFloat(image.height) / size.height)
        let frame = CGRect(origin: .zero, size: size)
        ctx.draw(image, in: frame)
        ctx.clip(to: frame)
        for mark in marks { mark.draw(in: ctx, bounds: frame) }
        guard let rendered = ctx.makeImage() else { throw AreaCaptureError.image }
        return rendered
    }

    static func reframe(_ frozen: CGImage, from original: CGRect, to selection: CGRect, adding fresh: CGImage?) throws -> CGImage {
        if original == selection { return frozen }
        if let fresh, !original.intersects(selection) { return fresh }
        if fresh == nil {
            let scaleX = CGFloat(frozen.width) / original.width, scaleY = CGFloat(frozen.height) / original.height
            let x = (selection.minX - original.minX) * scaleX, y = (original.maxY - selection.maxY) * scaleY
            let w = selection.width * scaleX, h = selection.height * scaleY
            if [x, y, w, h].allSatisfy({ abs($0 - $0.rounded()) < 0.0001 }),
               let crop = frozen.cropping(to: CGRect(x: x.rounded(), y: y.rounded(), width: w.rounded(), height: h.rounded())) {
                return crop
            }
        }
        let width = fresh?.width ?? Int((selection.width * CGFloat(frozen.width) / original.width).rounded())
        let height = fresh?.height ?? Int((selection.height * CGFloat(frozen.height) / original.height).rounded())
        let space = frozen.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        let ctx = try context(width: width, height: height, colorSpace: space)
        ctx.scaleBy(x: CGFloat(width) / selection.width, y: CGFloat(height) / selection.height)
        if let fresh { ctx.draw(fresh, in: CGRect(origin: .zero, size: selection.size)) }
        ctx.setBlendMode(.copy)
        ctx.draw(frozen, in: original.offsetBy(dx: -selection.minX, dy: -selection.minY))
        guard let reframed = ctx.makeImage() else { throw AreaCaptureError.image }
        return reframed
    }

    static func encode(_ image: CGImage, format: String) throws -> Data {
        let type: UTType
        switch format { case "png": type = .png; case "jpg": type = .jpeg; case "tiff": type = .tiff
        default: throw CocoaError(.fileWriteInapplicableStringEncoding) }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
        else { throw AreaCaptureError.image }
        let properties: CFDictionary? = format == "jpg" ? [kCGImageDestinationBackgroundColor: CGColor(gray: 1, alpha: 1)] as CFDictionary : nil
        CGImageDestinationAddImage(dest, image, properties)
        guard CGImageDestinationFinalize(dest) else { throw AreaCaptureError.image }
        return data as Data
    }

    static func preview(_ image: CGImage, maxSide: Int) throws -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > maxSide else { return image }
        let scale = Double(maxSide) / Double(longest)
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        let ctx = try context(width: width, height: height)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let resized = ctx.makeImage() else { throw AreaCaptureError.image }
        return resized
    }

    @MainActor static func captureTile(_ rect: CGRect, on screen: NSScreen, filter: SCContentFilter) async throws -> CaptureTile {
        let config = SCStreamConfiguration()
        config.sourceRect = CaptureGeometry.sourceRect(rect, screen: screen.frame)
        let scale = screen.backingScaleFactor
        config.width = Int((rect.width * scale).rounded())
        config.height = Int((rect.height * scale).rounded())
        guard config.width > 0, config.height > 0, config.width <= maxPixels / config.height else {
            throw AreaCaptureError.largeImage
        }
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try Task.checkCancellation()
        return CaptureTile(rect: rect, scale: scale, image: image)
    }

    /// Only intersecting portions are requested, at each display's native drawing scale.
    @MainActor static func capture(_ selection: CGRect, excludingApp: pid_t?) async throws -> CGImage {
        guard CGPreflightScreenCaptureAccess() else { throw AreaCaptureError.permission }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let excluded = content.applications.filter { $0.processID == excludingApp }
        let screens = NSScreen.screens
        let scale = screens.filter { $0.frame.intersects(selection) }.map(\.backingScaleFactor).max() ?? 1
        let pixelWidth = (selection.width * scale).rounded(), pixelHeight = (selection.height * scale).rounded()
        guard pixelWidth > 0, pixelHeight > 0, pixelWidth * pixelHeight <= Double(maxPixels) else {
            throw AreaCaptureError.largeImage
        }
        var tiles: [CaptureTile] = []
        for screen in screens {
            let rect = screen.frame.intersection(selection)
            guard !rect.isNull && !rect.isEmpty else { continue }
            guard let id = CaptureDisplay.id(of: screen),
                  let display = content.displays.first(where: { $0.displayID == id }) else {
                throw AreaCaptureError.displayChanged
            }
            guard excludingApp == nil || !excluded.isEmpty else { throw AreaCaptureError.image }
            let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
            tiles.append(try await captureTile(rect, on: screen, filter: filter))
        }
        return try await CaptureWorker.shared.run { [tiles] in try compose(tiles: tiles, in: selection) }
    }
}
