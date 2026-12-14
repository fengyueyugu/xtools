import CoreGraphics
import Foundation

/// One instance per drag. Samples are window origins in global AX points.
struct WindowShakeGesture {
    private static let travel: CGFloat = 24
    private static let window: TimeInterval = 2.6
    private static let pause: TimeInterval = 0.30

    private struct Sample {
        let point: CGPoint
        let time: TimeInterval
    }

    private var trail: [Sample] = []
    private var lastMotion: Sample?
    private var fired = false

    init() {}

    mutating func observe(origin: CGPoint, time: TimeInterval) -> Bool {
        guard !fired else { return false }
        guard origin.x.isFinite, origin.y.isFinite, time.isFinite else {
            trail.removeAll()
            lastMotion = nil
            return false
        }
        if let lastMotion, time - lastMotion.time > Self.pause || time < lastMotion.time {
            trail.removeAll(keepingCapacity: true)
            self.lastMotion = nil
        }
        guard origin != trail.last?.point else { return false }
        let sample = Sample(point: origin, time: time)
        // Tiny position fluctuations during a hold must not extend the gesture.
        if lastMotion.map({ hypot(origin.x - $0.point.x, origin.y - $0.point.y) >= 5 }) ?? true {
            lastMotion = sample
        }
        trail.removeAll { time - $0.time > Self.window }
        trail.append(sample)
        fired = hasThreeRoundTrips()
        return fired
    }

    private func hasThreeRoundTrips() -> Bool {
        // Estimate the direction from a complete stretch of movement, not a
        // short tangent at the final turn. Inspect suffixes so the approach
        // to the gesture does not determine its direction.
        guard trail.count >= 7 else { return false }
        var mean = CGPoint.zero
        var xx: CGFloat = 0, yy: CGFloat = 0, xy: CGFloat = 0
        var distance: CGFloat = 0
        var previous = trail[trail.count - 1].point
        for i in trail.indices.reversed() {
            let p = trail[i].point
            distance += hypot(p.x - previous.x, p.y - previous.y)
            previous = p
            let count = CGFloat(trail.count - i)
            let dx = p.x - mean.x, dy = p.y - mean.y
            mean.x += dx / count
            mean.y += dy / count
            xx += dx * (p.x - mean.x)
            yy += dy * (p.y - mean.y)
            xy += dx * (p.y - mean.y)
            guard count >= 7, distance >= 6 * Self.travel else { continue }

            // A near-circle has similar variance along both principal axes.
            let spread = xx + yy
            let contrast = hypot(xx - yy, 2 * xy)
            guard spread > 0, contrast >= 0.48 * spread else { continue }
            let angle = atan2(2 * xy, xx - yy) / 2
            let axis = CGPoint(x: cos(angle), y: sin(angle))
            if sixStrokes(from: i, along: axis) { return true }
        }
        return false
    }

    private func sixStrokes(from start: Int, along axis: CGPoint) -> Bool {
        var extreme: CGFloat = 0
        var direction: CGFloat = 0
        var strokes = 0
        let first = trail[start].point
        for sample in trail[(start + 1)...] {
            let value = (sample.point.x - first.x) * axis.x + (sample.point.y - first.y) * axis.y
            let delta = value - extreme
            if direction != 0 && delta * direction >= 0 {
                extreme = value
            } else if abs(delta) >= Self.travel {
                direction = delta.sign == .minus ? -1 : 1
                extreme = value
                strokes += 1
                if strokes == 6 { return true }
            }
        }
        return false
    }
}
