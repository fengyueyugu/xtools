import AppKit

/// Template glyphs share an 18-point grid so AppKit can tint the entire toolbar consistently.
enum CaptureGlyph {
    case arrow, rectangle, circle, ellipse, cover, text, number
    case shadow, undo, redo, reselect, close, check, disclosure, scroll, pencil, copy, background

    func image(disclosure: Bool = false) -> NSImage {
        let width: CGFloat = disclosure ? 27 : self == .disclosure ? 9 : 18
        let image = NSImage(size: CGSize(width: width, height: 18), flipped: false) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            context.translateBy(x: bounds.minX, y: bounds.maxY)
            context.scaleBy(x: 1, y: -1)
            context.setStrokeColor(CGColor(gray: 1, alpha: 1))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.setLineWidth(1.5)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            self.draw(in: context)
            if disclosure { Self.drawDisclosure(in: context, x: 18) }
            context.restoreGState()
            return true
        }
        image.isTemplate = true
        return image
    }

    private func draw(in context: CGContext) {
        func line(_ points: CGPoint...) {
            guard let first = points.first else { return }
            context.move(to: first)
            for point in points.dropFirst() { context.addLine(to: point) }
        }
        func rounded(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, radius: CGFloat = 2) -> CGPath {
            CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height),
                   cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        func corners(_ positions: [CGPoint], length: CGFloat) {
            for point in positions {
                let dx = point.x < 9 ? length : -length
                let dy = point.y < 9 ? length : -length
                line(.init(x: point.x, y: point.y + dy), point, .init(x: point.x + dx, y: point.y))
            }
        }
        let frameCorners = [CGPoint(x: 3, y: 3), CGPoint(x: 15, y: 3), CGPoint(x: 3, y: 15), CGPoint(x: 15, y: 15)]
        switch self {
        case .arrow:
            line(.init(x: 3.3, y: 14.7), .init(x: 14.7, y: 3.3))
            line(.init(x: 8.7, y: 3.3), .init(x: 14.7, y: 3.3), .init(x: 14.7, y: 9.3))
        case .rectangle:
            context.addPath(rounded(2.4, 4, 13.2, 10))
        case .circle:
            context.addEllipse(in: CGRect(x: 2.8, y: 2.8, width: 12.4, height: 12.4))
        case .ellipse:
            context.addEllipse(in: CGRect(x: 2, y: 4.8, width: 14, height: 8.4))
        case .cover:
            corners(frameCorners, length: 2.7)
            context.strokePath()
            context.addPath(rounded(4.6, 6.1, 8.8, 5.8, radius: 1.1))
            context.fillPath()
        case .text:
            context.setLineWidth(1.2)
            line(.init(x: 4.3, y: 3), .init(x: 13.7, y: 3))
            line(.init(x: 4.3, y: 15), .init(x: 13.7, y: 15))
            line(.init(x: 3, y: 4.3), .init(x: 3, y: 13.7))
            line(.init(x: 15, y: 4.3), .init(x: 15, y: 13.7))
            for point in frameCorners {
                context.addPath(rounded(point.x - 1.25, point.y - 1.25, 2.5, 2.5, radius: 0.25))
            }
            context.strokePath()
            context.setLineWidth(1.5)
            line(.init(x: 6.6, y: 6.5), .init(x: 11.4, y: 6.5))
            line(.init(x: 9, y: 6.5), .init(x: 9, y: 11.8))
        case .number:
            let flip = CGAffineTransform(translationX: 0, y: 18).scaledBy(x: 1, y: -1)
            let outline = CGMutablePath()
            outline.addPath(CaptureStepBadge.outline(in: CGRect(x: 3.35, y: 1.4, width: 11.3, height: 15.2)),
                            transform: flip)
            context.addPath(outline)
            context.addEllipse(in: CGRect(x: 6.5, y: 4.5, width: 5, height: 5))
            context.drawPath(using: .eoFill)
        case .shadow:
            context.addPath(rounded(2.8, 2.8, 9.7, 9.7))
            context.move(to: CGPoint(x: 15.3, y: 6.7))
            context.addLine(to: CGPoint(x: 15.3, y: 12.8))
            context.addQuadCurve(to: CGPoint(x: 12.8, y: 15.3), control: CGPoint(x: 15.3, y: 15.3))
            context.addLine(to: CGPoint(x: 6.7, y: 15.3))
        case .undo, .redo:
            if self == .redo {
                context.translateBy(x: 18, y: 0)
                context.scaleBy(x: -1, y: 1)
            }
            line(.init(x: 7, y: 3.6), .init(x: 3, y: 7.4), .init(x: 7, y: 11.2))
            context.move(to: CGPoint(x: 3, y: 7.4))
            context.addLine(to: CGPoint(x: 11, y: 7.4))
            context.addCurve(to: CGPoint(x: 11, y: 14.6), control1: CGPoint(x: 16.5, y: 7.4),
                             control2: CGPoint(x: 16.5, y: 14.6))
            context.addLine(to: CGPoint(x: 8, y: 14.6))
        case .reselect:
            corners(frameCorners, length: 3.5)
            line(.init(x: 7, y: 9), .init(x: 11, y: 9))
            line(.init(x: 9, y: 7), .init(x: 9, y: 11))
        case .close:
            line(.init(x: 4.5, y: 4.5), .init(x: 13.5, y: 13.5))
            line(.init(x: 13.5, y: 4.5), .init(x: 4.5, y: 13.5))
        case .check:
            line(.init(x: 3.7, y: 9.2), .init(x: 7.2, y: 12.7), .init(x: 14.3, y: 5.3))
        case .disclosure:
            Self.drawDisclosure(in: context, x: 0)
        case .scroll:
            context.addPath(rounded(4.1, 2.5, 9.8, 13))
            for y in [6.0, 9.0, 12.0] { line(.init(x: 7.0, y: y), .init(x: 11, y: y)) }
        case .pencil:
            line(.init(x: 8.9, y: 3.6), .init(x: 3.5, y: 3.6), .init(x: 3.5, y: 14.5),
                 .init(x: 14.4, y: 14.5), .init(x: 14.4, y: 9.2))
            line(.init(x: 7.7, y: 10.4), .init(x: 8.2, y: 7.7), .init(x: 13.4, y: 2.5),
                 .init(x: 15.6, y: 4.7), .init(x: 10.4, y: 9.9), .init(x: 7.7, y: 10.4))
        case .copy:
            context.addPath(rounded(6.2, 6.2, 9, 9.1))
            context.move(to: CGPoint(x: 11.5, y: 2.8))
            context.addLine(to: CGPoint(x: 5, y: 2.8))
            context.addQuadCurve(to: CGPoint(x: 2.8, y: 5), control: CGPoint(x: 2.8, y: 2.8))
            context.addLine(to: CGPoint(x: 2.8, y: 11.5))
        case .background:
            line(.init(x: 2.5, y: 9.0), .init(x: 8, y: 3.7), .init(x: 13.5, y: 9.1), .init(x: 8, y: 14.5))
            context.closePath()
            line(.init(x: 6.6, y: 6.6), .init(x: 6.6, y: 2.4), .init(x: 9.2, y: 2.4))
            context.strokePath()
            context.move(to: CGPoint(x: 14.7, y: 10.8))
            context.addQuadCurve(to: CGPoint(x: 16.5, y: 13.9), control: CGPoint(x: 16.5, y: 12.7))
            context.addQuadCurve(to: CGPoint(x: 13.2, y: 13.9), control: CGPoint(x: 14.9, y: 16.1))
            context.addQuadCurve(to: CGPoint(x: 14.7, y: 10.8), control: CGPoint(x: 13.2, y: 12.7))
            context.fillPath()
        }
        context.strokePath()
    }

    private static func drawDisclosure(in context: CGContext, x: CGFloat) {
        context.setLineWidth(1.25)
        context.move(to: CGPoint(x: x + 1.8, y: 7.8))
        context.addLine(to: CGPoint(x: x + 4.5, y: 10.4))
        context.addLine(to: CGPoint(x: x + 7.2, y: 7.8))
        context.strokePath()
    }
}
