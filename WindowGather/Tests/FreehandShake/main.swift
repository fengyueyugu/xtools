import Foundation
import CoreGraphics

func triggers(_ path: [CGPoint], duration: Double) -> Bool {
    var detector = WindowShakeGesture()
    return path.enumerated().contains { i, p in
        detector.observe(origin: p, time: Double(i) * duration / Double(path.count - 1))
    }
}

func path(phase: Double, skew: Double, angle: Double, trips: Int = 3) -> [CGPoint] {
    (0...(trips * 20)).map { i in
        let t = Double(i) * .pi / 10
        let x = 40 * cos(t)
        let y = skew * sin(2 * t + phase)
        return CGPoint(x: -830 + x * cos(angle) - y * sin(angle),
                       y: 410 + x * sin(angle) + y * cos(angle))
    }
}

var failures = 0
for skew: Double in [0, 4, 8, 12, 16] {
    var hits = 0
    for n in 0..<100 {
        let phase = Double(n) * .pi / 50
        if triggers(path(phase: phase, skew: skew, angle: 0), duration: 1.2) { hits += 1 }
    }
    print("3 round trips, 80 pt travel, ±\(Int(skew)) pt off axis: \(hits)/100")
    if hits != 100 { failures += 1 }
}
for theta: Double in [0, 0.35, .pi/4, .pi/2, 2.8] {
    let hand = path(phase: 0.37, skew: 13, angle: theta)
    if !triggers(hand, duration: 2.35) { failures += 1; print("FAIL: continuous, slower shake",theta) }
    if triggers(path(phase: 0.5, skew: 14, angle: theta, trips: 2), duration: 0.8) {
        failures += 1; print("FAIL: two round trips",theta)
    }
    if triggers(hand, duration: 4) { failures += 1; print("FAIL: too slow",theta) }
}
if failures > 0 { exit(1) }
print("PASS: off-axis drift, rotation, continuous movement, two trips and slow motion")

// A fast diagonal shake with irregular turns, translated to the origin.
let diagonal: [CGPoint] = [
    (0,0), (61,-5), (94,-7), (117,-7), (129,-6), (133,-3),
    (109,6), (52,20), (3,32), (-26,40), (-43,45), (-8,34),
    (63,10), (107,-5), (136,-15), (152,-20), (124,-8), (79,13),
    (47,32), (30,47), (32,56), (50,58), (68,58), (80,58),
    (85,58), (74,62), (53,71)
].map { CGPoint(x: $0.0, y: $0.1) }
do {
    guard triggers(diagonal, duration: 0.46) else { print("FAIL: unequal diagonal strokes"); exit(1) }
    print("PASS: unequal diagonal strokes")
}
