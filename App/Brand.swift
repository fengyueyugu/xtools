import AppKit

enum Brand {
    private static let menuImage = makeImage(size: 17, template: true)
    private static let panelImage = makeImage(size: 34, template: false)

    static func mark(size: CGFloat, template: Bool = false) -> NSImage {
        if template && size == 17 { return menuImage }
        if !template && size == 34 { return panelImage }
        return makeImage(size: size, template: template)
    }

    private static func makeImage(size: CGFloat, template: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: rect.width / 256, y: rect.height / 256)
            if template {
                drawMenuMark(context)
            } else {
                drawCase(context, compact: size <= 48)
            }
            return true
        }
        image.isTemplate = template
        return image
    }

    private static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

    private static func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
        let rgb = [CGFloat((hex >> 16) & 255), CGFloat((hex >> 8) & 255), CGFloat(hex & 255)]
        return CGColor(colorSpace: srgb, components: rgb.map { $0 / 255 } + [alpha])!
    }

    private static func rounded(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height),
               cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private static func path(_ build: (CGMutablePath) -> Void) -> CGPath {
        let p = CGMutablePath()
        build(p)
        return p
    }

    private static func fill(_ c: CGContext, _ shape: CGPath, _ hex: Int, alpha: CGFloat = 1) {
        c.setFillColor(color(hex, alpha))
        c.addPath(shape)
        c.fillPath()
    }

    private static func stroke(_ c: CGContext, _ shape: CGPath, _ hex: Int, width: CGFloat, alpha: CGFloat = 1) {
        c.setStrokeColor(color(hex, alpha))
        c.setLineWidth(width)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        c.addPath(shape)
        c.strokePath()
    }

    /// Coordinates run from the rear rim of the lid toward the foot of the case.
    private static func material(_ c: CGContext, _ shape: CGPath, _ stops: [Int], diagonal: Bool = false) {
        let bounds = shape.boundingBoxOfPath
        guard let gradient = CGGradient(colorsSpace: srgb,
                                        colors: stops.map { color($0) } as CFArray, locations: nil) else { return }
        c.saveGState()
        c.addPath(shape)
        c.clip()
        c.drawLinearGradient(gradient, start: CGPoint(x: bounds.minX, y: bounds.minY),
                             end: CGPoint(x: diagonal ? bounds.maxX : bounds.minX, y: bounds.maxY),
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }

    private static func drawCase(_ c: CGContext, compact: Bool) {
        let plate = rounded(17, 17, 222, 222, 48)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: 2), blur: 3.5, color: color(0x1A2030, 0.30))
        fill(c, plate, 0xC8C9CF)
        c.restoreGState()
        material(c, plate, [0xFBF9F2, 0xE7E8EA, 0xBBC1CD], diagonal: true)
        if !compact { stroke(c, rounded(18.2, 18, 219.6, 219, 47), 0xFFFFFF, width: 1.1, alpha: 0.70) }

        // The front stamping is drawn in its own plane. The rear edge recedes to the right.
        c.saveGState()
        defer { c.restoreGState() }
        c.translateBy(x: 30, y: 122)
        c.concatenate(CGAffineTransform(a: 1.02, b: -0.064, c: 0, d: 1.02, tx: 0, ty: 0))
        let outline = path { p in
            p.move(to: .init(x: 2, y: 0))
            p.addLine(to: .init(x: 18, y: -23))
            p.addQuadCurve(to: .init(x: 26, y: -27), control: .init(x: 20, y: -27))
            p.addLine(to: .init(x: 183, y: -27))
            p.addQuadCurve(to: .init(x: 190, y: -19), control: .init(x: 191, y: -27))
            p.addLine(to: .init(x: 190, y: 58))
            p.addQuadCurve(to: .init(x: 184, y: 68), control: .init(x: 190, y: 65))
            p.addLine(to: .init(x: 172, y: 81))
            p.addQuadCurve(to: .init(x: 160, y: 87), control: .init(x: 166, y: 87))
            p.addLine(to: .init(x: 12, y: 87))
            p.addQuadCurve(to: .init(x: 2, y: 77), control: .init(x: 2, y: 87))
            p.closeSubpath()
        }
        c.saveGState()
        c.setShadow(offset: CGSize(width: 1, height: 6), blur: 8, color: color(0x202842, 0.38))
        fill(c, outline, 0x1C2740)
        c.restoreGState()

        let cheek = path { p in
            p.move(to: .init(x: 164, y: 1))
            p.addLine(to: .init(x: 189, y: -24))
            p.addQuadCurve(to: .init(x: 191, y: -16), control: .init(x: 192, y: -23))
            p.addLine(to: .init(x: 189, y: 60))
            p.addQuadCurve(to: .init(x: 185, y: 68), control: .init(x: 189, y: 65))
            p.addLine(to: .init(x: 169, y: 84))
            p.addLine(to: .init(x: 164, y: 85))
            p.closeSubpath()
        }
        material(c, cheek, [0x465278, 0x283652, 0x18263D], diagonal: true)
        let front = rounded(2, -1, 170, 87, 10)
        material(c, front, [0x53648A, 0x384A73, 0x253554], diagonal: true)
        if !compact {
            stroke(c, rounded(4, 3, 165.5, 81, 9), 0xC4D0E4, width: 1, alpha: 0.20)
            // The raised front stamping catches light along its lower lip.
            let stamping = rounded(17, 38, 139, 36, 7)
            fill(c, stamping, 0x243353, alpha: 0.42)
            stroke(c, stamping, 0xA6B6CF, width: 1.1, alpha: 0.30)
            for x in [CGFloat(28), 143] {
                material(c, rounded(x, 47, 4, 20, 2), [0x536484, 0x263654], diagonal: true)
            }
            for y in [CGFloat(48), 55, 62] {
                fill(c, rounded(66, y + 1, 41, 2.8, 1.4), 0x9DABC0, alpha: 0.36)
                fill(c, rounded(66, y, 41, 2.2, 1.1), 0x1C2A45, alpha: 0.82)
            }
        }

        let lidTop = path { p in
            p.move(to: .init(x: 4, y: 1))
            p.addLine(to: .init(x: 19, y: -22))
            p.addQuadCurve(to: .init(x: 26, y: -27), control: .init(x: 21, y: -27))
            p.addLine(to: .init(x: 183, y: -27))
            p.addQuadCurve(to: .init(x: 188, y: -21), control: .init(x: 190, y: -27))
            p.addLine(to: .init(x: 173, y: 2))
            p.closeSubpath()
        }
        material(c, lidTop, [0xA0ADC7, 0x7082A6, 0x54678E], diagonal: true)
        if !compact {
            // Shallow tooling grooves follow the lid plane behind the handle.
            for x in [CGFloat(24), 31, 155, 162] {
                let groove = path { p in
                    p.move(to: .init(x: x, y: -5))
                    p.addLine(to: .init(x: x + 10, y: -20))
                }
                stroke(c, groove, 0x344B6F, width: 2.2, alpha: 0.52)
                c.saveGState()
                c.translateBy(x: 1, y: 0.7)
                stroke(c, groove, 0xB9C6DC, width: 1, alpha: 0.65)
                c.restoreGState()
            }
        }
        material(c, rounded(0, -1, 175, 25, 6), [0x7183A9, 0x5A6C95, 0x495B82])
        fill(c, rounded(1, 22.5, 173, compact ? 5.5 : 3.7, 1.8), 0x1B273E)
        let sideSeam = path { p in
            p.move(to: .init(x: 174, y: 23.4))
            p.addLine(to: .init(x: 189.6, y: 1))
        }
        stroke(c, sideSeam, 0x18253D, width: compact ? 5 : 3)
        if !compact {
            fill(c, rounded(6, 0.3, 161, 1.5, 0.7), 0xD4DDEE, alpha: 0.72)
            fill(c, rounded(5, 26.7, 163, 1, 0.5), 0x99ABC5, alpha: 0.59)
            let rim = path { p in
                p.move(to: .init(x: 21, y: -22))
                p.addQuadCurve(to: .init(x: 28, y: -25.5), control: .init(x: 24, y: -25.5))
                p.addLine(to: .init(x: 181, y: -25.5))
            }
            stroke(c, rim, 0xE4EAF1, width: 1, alpha: 0.75)
        }

        // Two forged mounting shoes and a bent handle leave a recognisable open arch.
        for x in [CGFloat(39), 122] {
            material(c, rounded(x, -18, 26, 10, 4), [0x7B89A2, 0x303B55])
        }
        let handle = path { p in
            p.move(to: .init(x: 44, y: -13))
            p.addLine(to: .init(x: 44, y: -42))
            p.addQuadCurve(to: .init(x: 60, y: -58), control: .init(x: 44, y: -58))
            p.addLine(to: .init(x: 126, y: -58))
            p.addQuadCurve(to: .init(x: 142, y: -42), control: .init(x: 142, y: -58))
            p.addLine(to: .init(x: 142, y: -13))
            p.addLine(to: .init(x: 129, y: -13))
            p.addLine(to: .init(x: 129, y: -39))
            p.addQuadCurve(to: .init(x: 123, y: -45), control: .init(x: 129, y: -45))
            p.addLine(to: .init(x: 64, y: -45))
            p.addQuadCurve(to: .init(x: 58, y: -39), control: .init(x: 58, y: -45))
            p.addLine(to: .init(x: 58, y: -13))
            p.closeSubpath()
        }
        material(c, handle, [0x51617D, 0x27344C, 0x1D293D], diagonal: true)
        if !compact {
            stroke(c, handle, 0x17253A, width: 1.3)
            material(c, rounded(59, -59, 69, 15, 6), [0x7E8BA2, 0x47556F, 0x29364D])
            fill(c, rounded(64, -56.7, 59, 1.3, 0.6), 0xD9DFE9, alpha: 0.7)
        }

        for x in [CGFloat(24), 126] {
            drawClasp(c, x: x, compact: compact)
        }
    }

    private static func drawClasp(_ c: CGContext, x: CGFloat, compact: Bool) {
        c.saveGState()
        defer { c.restoreGState() }
        c.translateBy(x: x, y: 8)
        let surround = rounded(-1, -1, 25, 37, 4.4)
        fill(c, surround, 0x1D2C42)
        if compact {
            material(c, rounded(1, 0, 22, 31, 3), [0xFFCD83, 0xF3873D])
            fill(c, rounded(3, 7, 18, 4, 1), 0x804422)
            return
        }
        material(c, rounded(0, -1, 23, 35.5, 4), [0x98A1AF, 0x39445B, 0x27364C], diagonal: true)
        material(c, rounded(2.5, -1, 18, 32, 3.4), [0xFFCC85, 0xE28A45, 0x9B4F25], diagonal: true)
        fill(c, rounded(5.1, 3.3, 13, 7.2, 1.7), 0x5A3D32)
        material(c, rounded(1.3, 3, 20.7, 3.3, 1.5), [0xFFDC9A, 0xCA7139])
        material(c, rounded(2.2, 13.1, 18.6, 16.6, 2.2), [0xFFBF73, 0xEC8B42, 0xC46C31])
        fill(c, rounded(4.1, 13.2, 14.6, 1.3, 0.6), 0xFFE0A6)
        let dimple = CGPath(ellipseIn: CGRect(x: 9.6, y: 23.6, width: 3.5, height: 3.5), transform: nil)
        fill(c, dimple, 0x8D4927)
    }

    private static func drawMenuMark(_ c: CGContext) {
        // At menu size, transparent gaps carry the handle and buckles in both appearances.
        let silhouette = CGMutablePath()
        silhouette.addRoundedRect(in: CGRect(x: 70, y: 22, width: 116, height: 74), cornerWidth: 22, cornerHeight: 22)
        silhouette.addRoundedRect(in: CGRect(x: 92, y: 43, width: 72, height: 35), cornerWidth: 9, cornerHeight: 9)
        c.addPath(silhouette)
        c.setFillColor(CGColor(gray: 0, alpha: 1))
        c.fillPath(using: .evenOdd)
        let lid = path { p in
            p.move(to: .init(x: 11, y: 116))
            p.addLine(to: .init(x: 28, y: 83))
            p.addQuadCurve(to: .init(x: 46, y: 73), control: .init(x: 33, y: 73))
            p.addLine(to: .init(x: 212, y: 73))
            p.addQuadCurve(to: .init(x: 229, y: 84), control: .init(x: 224, y: 73))
            p.addLine(to: .init(x: 245, y: 116))
            p.addLine(to: .init(x: 245, y: 135))
            p.addLine(to: .init(x: 11, y: 135))
            p.closeSubpath()
        }
        fill(c, lid, 0)
        fill(c, rounded(13, 153, 230, 76, 15), 0)
        fill(c, rounded(53, 121, 25, 50, 5), 0)
        fill(c, rounded(177, 121, 25, 50, 5), 0)
    }
}
