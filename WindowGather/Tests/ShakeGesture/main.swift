import Foundation
import CoreGraphics

func check(_ result: Bool, _ message: String) {
    if !result {
        print("FAIL: \(message)")
        exit(1)
    }
}

func hits(_ path: [CGPoint], step: TimeInterval = 0.13) -> [Int] {
    var gesture = WindowShakeGesture()
    return path.indices.filter { gesture.observe(origin: path[$0], time: Double($0) * step) }
}

func strokes(_ x: CGFloat, _ y: CGFloat, count: Int = 6) -> [CGPoint] {
    (0...count).map { i in
        CGPoint(x: -1680 + (i.isMultiple(of: 2) ? 0 : x), y: -320 + (i.isMultiple(of: 2) ? 0 : y))
    }
}

check(hits(strokes(24, 0, count: 14)) == [6], "three round trips trigger once per drag")
check(hits(strokes(0, -57)) == [6], "vertical")
check(hits(strokes(-18, 18)) == [6], "diagonal distance is measured in two dimensions")
check(hits(strokes(80, -40, count: 5)).isEmpty, "five legs are not enough")
check(hits(strokes(21, 0, count: 12)).isEmpty, "short back-and-forth jitter")
check(hits(strokes(48, 0), step: 0.32).isEmpty, "too slow")
check(hits((0...80).map { CGPoint(x: $0 * 9, y: $0 % 3) }, step: 0.01).isEmpty, "ordinary move")
check(hits((0...90).map { CGPoint(x: $0 % 4, y: $0 % 7) }, step: 0.01).isEmpty, "noise")

var sampled: [CGPoint] = []
for i in 0...90 {
    let progress = CGFloat(i % 30)
    sampled.append(CGPoint(x: 4 * min(progress, 30 - progress), y: CGFloat(i % 5) - 2))
}
let fast = hits(sampled, step: 0.012)
check(fast.count == 1 && (81...90).contains(fast[0]), "noisy, densely sampled drag")
let moved = [CGPoint(x: -1680, y: 540)] + strokes(52, 0)
check(hits(moved) == [7], "an unrelated movement before shaking does not count")

// The hand can drift vertically and describe a small arc on each horizontal pass.
for phase: CGFloat in [0, .pi / 4, .pi / 2] {
    let arc = (0...60).map { i -> CGPoint in
        let t = CGFloat(i) * .pi / 10
        return CGPoint(x: -35 * cos(t), y: 6 * sin(2 * t + phase) + CGFloat(i) / 4)
    }
    check(hits(arc, step: 0.02).count == 1, "lateral drift on a 70pt stroke")
}

for radius: CGFloat in [14, 20, 32, 90] {
    for samples in [4, 8, 24, 60] {
        let circle = (0...(samples * 4)).map { i -> CGPoint in
            let t = CGFloat(i) * 2 * .pi / CGFloat(samples)
            return CGPoint(x: radius * cos(t), y: radius * sin(t))
        }
        check(hits(circle, step: 0.36 / Double(samples)).isEmpty, "circle \(radius) at \(samples) samples")
    }
}

var paused = WindowShakeGesture()
for (index, point) in strokes(46, 0, count: 4).enumerated() {
    check(!paused.observe(origin: point, time: Double(index) * 0.1), "before pause")
}
for (index, point) in strokes(46, 0).enumerated() {
    check(paused.observe(origin: point, time: 1 + Double(index) * 0.1) == (index == 6), "restart after pause")
}
print("PASS: six alternating strokes, one trigger per drag, all axes, pause, noise, circles and ordinary motion")
