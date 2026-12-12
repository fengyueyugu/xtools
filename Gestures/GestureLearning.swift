import CoreGraphics
import Foundation

/// Only completed recognizer events can advance practice. The demonstration has its own
/// input source and clock; drawing a demonstration never synthesizes a gesture event.
struct GestureLesson: Identifiable {
    enum Phase: Equatable { case demonstrating, practicing, passed }
    static let goal = 3
    static let demonstrationDuration = 1.55

    let id = UUID()
    let target: TrackpadGesture
    let demonstrationStart = Date()
    private(set) var phase = Phase.demonstrating
    private(set) var streak = 0
    private(set) var mismatch: TrackpadGesture?
    private var practiceStarted: TimeInterval = 0
    private var firstFourInPractice = false
    private var lastCompletion = -Double.infinity

    init(target: TrackpadGesture) {
        self.target = target
    }

    mutating func beginPractice(at timestamp: TimeInterval) {
        guard phase == .demonstrating else { return }
        practiceStarted = timestamp
        phase = .practicing
    }

    mutating func observe(_ gesture: TrackpadGesture, began: TimeInterval, completedAt: TimeInterval? = nil) {
        guard phase == .practicing else { return }
        if gesture.doubleTap == target { return }
        if gesture == .firstFourTap {
            firstFourInPractice = began >= practiceStarted
            return
        }
        let stamp = completedAt ?? began
        guard gesture.isFinal, began >= practiceStarted, stamp > lastCompletion else { return }
        if gesture == .fourDoubleTap && !firstFourInPractice { return }
        firstFourInPractice = false
        lastCompletion = stamp
        if gesture == target {
            streak += 1
            mismatch = nil
            if streak == Self.goal { phase = .passed }
        } else {
            streak = 0
            mismatch = gesture
        }
    }
}

extension TrackpadGesture {
    enum SwipeDirection { case left, right, up, down }
    enum Motion {
        case tip(left: Bool)
        case tap(Int, twice: Bool)
        case swipe(Int, SwipeDirection)
    }

    var isFinal: Bool { self != .none && self != .firstFourTap }

    var motion: Motion? {
        switch self {
        case .none, .firstFourTap: nil
        case .leftTap: .tip(left: true)
        case .rightTap: .tip(left: false)
        case .twoTap: .tap(2, twice: false)
        case .twoDoubleTap: .tap(2, twice: true)
        case .threeDoubleTap: .tap(3, twice: true)
        case .fiveDoubleTap: .tap(5, twice: true)
        case .threeTap: .tap(3, twice: false)
        case .fourDoubleTap: .tap(4, twice: true)
        case .fiveTap: .tap(5, twice: false)
        case .twoLeft: .swipe(2, .left)
        case .twoRight: .swipe(2, .right)
        case .twoUp: .swipe(2, .up)
        case .twoDown: .swipe(2, .down)
        case .threeLeft: .swipe(3, .left)
        case .threeRight: .swipe(3, .right)
        case .threeUp: .swipe(3, .up)
        case .threeDown: .swipe(3, .down)
        case .fourLeft: .swipe(4, .left)
        case .fourRight: .swipe(4, .right)
        case .fourUp: .swipe(4, .up)
        case .fourDown: .swipe(4, .down)
        case .fiveLeft: .swipe(5, .left)
        case .fiveRight: .swipe(5, .right)
        case .fiveUp: .swipe(5, .up)
        case .fiveDown: .swipe(5, .down)
        }
    }

    var instruction: String {
        switch motion {
        case .tip(let left):
            return "一指留在板上，另一指在它的" + (left ? "左" : "右") + "侧轻点并抬起。"
        case .tap(let fingers, twice: true):
            return "\(fingers) 指一起轻点并全部抬起，在原处再轻点一次。"
        case .tap(let fingers, twice: false):
            return "\(fingers) 指同时轻点，然后一起抬起。"
        case .swipe(let fingers, let direction):
            let side = switch direction { case .left: "左"; case .right: "右"; case .up: "上"; case .down: "下" }
            return "\(fingers) 指一起向" + side + "滑动，然后抬起。"
        case nil: return ""
        }
    }

    var demoSymbol: String {
        switch motion {
        case .swipe(_, .left): "arrow.left"
        case .swipe(_, .right): "arrow.right"
        case .swipe(_, .up): "arrow.up"
        case .swipe(_, .down): "arrow.down"
        case .tap(_, twice: true): "repeat"
        default: "hand.tap"
        }
    }

    struct DemoTouch {
        let position: CGPoint
        let strength: Double
    }

    func demoTouches(at fraction: Double) -> [DemoTouch] {
        let seconds = min(1.0, max(0.0, fraction)) * GestureLesson.demonstrationDuration
        func contact(_ start: Double, _ end: Double) -> Double {
            max(0, min(1, (seconds-start)/0.035, (end-seconds)/0.035))
        }
        func row(_ count: Int, dx: Double = 0, dy: Double = 0, strength: Double) -> [DemoTouch] {
            (0..<count).map { index in
                let offset = Double(index) - Double(count-1)/2
                return DemoTouch(position: CGPoint(x: 0.5 + offset * 0.095 + dx, y: 0.5 + dy), strength: strength)
            }
        }
        switch motion {
        case .tip(let left):
            let direction = left ? -1.0 : 1.0
            return [
                DemoTouch(position: CGPoint(x:0.5-direction*0.075, y:0.51), strength:contact(0.45,1.15)),
                DemoTouch(position: CGPoint(x:0.5+direction*0.075, y:0.49), strength:contact(0.82,0.96))
            ]
        case .tap(let count, let twice):
            let strength = twice ? max(contact(0.56,0.70),contact(0.84,0.99)) : contact(0.77,0.95)
            return row(count, strength:strength)
        case .swipe(let count, let direction):
            let distance = (min(1.0,max(0.0,(seconds-0.52)/0.55))-0.5)*0.37
            let strength = contact(0.45,1.14)
            switch direction {
            case .left: return row(count,dx:-distance,strength:strength)
            case .right: return row(count,dx:distance,strength:strength)
            case .up: return row(count,dy:distance,strength:strength)
            case .down: return row(count,dy:-distance,strength:strength)
            }
        case nil: return []
        }
    }
}
