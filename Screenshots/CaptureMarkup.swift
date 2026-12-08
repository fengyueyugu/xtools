import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

enum MarkupTool: CaseIterable {
    case arrow, rectangle, cover
}

struct CaptureMark {
    let tool: MarkupTool
    let start: CGPoint
    var end: CGPoint

    var isVisible: Bool {
        switch tool {
        case .arrow: return hypot(end.x - start.x, end.y - start.y) >= 4
        case .rectangle, .cover: return abs(end.x - start.x) >= 2 && abs(end.y - start.y) >= 2
        }
    }

    /// Coordinates are in points, relative to the lower-left corner of the captured region.
    func draw(in context: CGContext) {
        guard isVisible else { return }
        let path = CGMutablePath()
        switch tool {
        case .cover:
            context.saveGState()
            context.setShouldAntialias(false)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CaptureGeometry.rect(between: start, and: end))
            context.restoreGState()
            return
        case .rectangle:
            path.addRect(CaptureGeometry.rect(between: start, and: end))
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
        }
        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for (color, width) in [(CGColor(gray: 1, alpha: 0.9), 4.5), (CGColor(srgbRed: 0.91, green: 0.16, blue: 0.13, alpha: 1), 3.0)] {
            context.setLineWidth(width); context.setStrokeColor(color)
            context.addPath(path); context.strokePath()
        }
        context.restoreGState()
    }
}

enum CaptureGeometry {
    static func rect(between a: CGPoint, and b: CGPoint) -> CGRect {
        CGRect(x: min(a.x,b.x), y: min(a.y,b.y), width: abs(a.x-b.x), height: abs(a.y-b.y))
    }

    static func point(_ point: CGPoint, inside rect: CGRect) -> CGPoint {
        CGPoint(x: min(rect.maxX, max(rect.minX, point.x)), y: min(rect.maxY, max(rect.minY, point.y)))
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

enum CaptureRaster {
    private static func context(width: Int, height: Int) throws -> CGContext {
        guard width > 0, height > 0, width <= 64_000_000 / height else { throw AreaCaptureError.largeImage }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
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
        for mark in marks { mark.draw(in: ctx) }
        guard let rendered = ctx.makeImage() else { throw AreaCaptureError.image }
        return rendered
    }

    static func encode(_ image: CGImage, format: String) throws -> Data {
        let type: UTType
        switch format { case "png": type = .png; case "jpg": type = .jpeg; case "tiff": type = .tiff
        default: throw CocoaError(.fileWriteInapplicableStringEncoding) }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
        else { throw AreaCaptureError.image }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw AreaCaptureError.image }
        return data as Data
    }

    @MainActor static func captureTile(_ rect: CGRect, on screen: NSScreen, filter: SCContentFilter) async throws -> CaptureTile {
        let config = SCStreamConfiguration()
        config.sourceRect = CaptureGeometry.sourceRect(rect, screen: screen.frame)
        let scale = screen.backingScaleFactor
        config.width = Int((rect.width * scale).rounded())
        config.height = Int((rect.height * scale).rounded())
        guard config.width > 0, config.height > 0, config.width <= 64_000_000 / config.height else {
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
        guard pixelWidth > 0, pixelHeight > 0, pixelWidth * pixelHeight <= 64_000_000 else {
            throw AreaCaptureError.largeImage
        }
        var tiles: [CaptureTile] = []
        for screen in screens {
            let rect = screen.frame.intersection(selection)
            guard !rect.isNull && !rect.isEmpty else { continue }
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let display = content.displays.first(where: { $0.displayID == id.uint32Value }) else {
                throw AreaCaptureError.displayChanged
            }
            guard excludingApp == nil || !excluded.isEmpty else { throw AreaCaptureError.image }
            let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
            tiles.append(try await captureTile(rect, on: screen, filter: filter))
        }
        return try compose(tiles: tiles, in: selection)
    }
}
