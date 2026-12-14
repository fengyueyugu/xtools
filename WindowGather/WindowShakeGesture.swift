import CoreGraphics
import Foundation

/// One instance per drag. Samples are window origins in global AX points.
struct WindowShakeGesture {
    private static let travel: CGFloat = 24
    private static let window: TimeInterval = 1.8
    private static let pause: TimeInterval = 0.38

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
        fired = hasThreeRoundTrips(endingAt: origin)
        return fired
    }

    private func hasThreeRoundTrips(endingAt end: CGPoint) -> Bool {
        // Measure backwards so a long drag before the shake doesn't define its axis.
        guard trail.count >= 7, let start = trail.reversed().first(where: {
            hypot($0.point.x - end.x, $0.point.y - end.y) >= Self.travel
        }) else { return false }
        let length = hypot(start.point.x - end.x, start.point.y - end.y)
        let axis = CGPoint(x: (start.point.x - end.x) / length, y: (start.point.y - end.y) / length)
        var previousTurn = end, turn = end
        var direction: CGFloat = 1
        var strokes = 0
        for sample in trail.reversed().dropFirst() {
            let dx = sample.point.x - turn.x, dy = sample.point.y - turn.y
            let advance = (dx * axis.x + dy * axis.y) * direction
            let sideways = abs(dx * axis.y - dy * axis.x)
            // Longer strokes allow more drift. Circles reverse their projection
            // too, but move across the axis by much more near each turn.
            let span = hypot(previousTurn.x - turn.x, previousTurn.y - turn.y)
            let drift = min(16, max(8, span / 4))
            guard sideways <= max(drift, abs(advance) * 0.62) else { return false }
            if advance < 0 {
                turn = sample.point
            } else if advance >= Self.travel {
                strokes += 1
                if strokes == 6 { return true }
                direction.negate()
                previousTurn = turn
                turn = sample.point
            }
        }
        return false
    }
}
