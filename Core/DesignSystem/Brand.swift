import AppKit

/// Option D uses its rendered artwork for the Dock, and the same four corner shapes
/// as a monochrome template where macOS supplies the tint.
enum Brand {
    private static let installedIcon = Bundle.main.url(forResource: "AppIcon", withExtension: "icns").flatMap(NSImage.init(contentsOf:))
    private static let statusMark = template(size: 17)

    static func mark(size: CGFloat, template monochrome: Bool = false) -> NSImage {
        if monochrome { return size == 17 ? statusMark : template(size: size) }
        let bounds = NSRect(x: 0, y: 0, width: size, height: size)
        let artwork = installedIcon ?? template(size: size)
        return NSImage(size: bounds.size, flipped: false) { _ in
            artwork.draw(in: bounds)
            return true
        }
    }

    private static func template(size: CGFloat) -> NSImage {
        let icon = NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            c.saveGState()
            defer { c.restoreGState() }
            c.scaleBy(x: size/20, y: size/20)
            c.setStrokeColor(NSColor.black.cgColor)
            c.setLineWidth(3.5)
            c.setLineCap(.round); c.setLineJoin(.round)
            for (x, y, dx, dy) in [(3.0,3.0,1.0,1.0),(17,3,-1,1),(3,17,1,-1),(17,17,-1,-1)] {
                c.move(to: CGPoint(x: x+dx*4.5,y:y))
                c.addLine(to: CGPoint(x:x,y:y))
                c.addLine(to: CGPoint(x:x,y:y+dy*4.5))
                c.strokePath()
            }
            return true
        }
        icon.isTemplate = true
        return icon
    }
}
