import Foundation

extension RecentTests {
    static func gestures(_ defaults: UserDefaults) {
        var taps = PendingGestureTaps<Int, Int>()
        let a = taps.arm(11, for: 1)
        let b = taps.arm(12, for: 1)
        let c = taps.arm(21, for: 2)
        check(taps.single(a, for: 1) == 11, "an independent second tap cannot replace a delayed single")
        check(taps.double(for: 1) == 12 && taps.single(b, for: 1) == nil, "double consumes only the matched single")
        check(taps.single(c, for: 2) == 21 && taps.double(for: 2) == nil, "devices and timeouts remain independent")
        let rules = GestureBindingStore(defaults: defaults)
        let single = GestureBinding(trigger: .threeTap, scope: .allApps, action: .toolCommand(.recognizeRegion))
        let ignore = GestureBinding(trigger: .threeDoubleTap, scope: .application(id: "test.app", name: "Test"), action: .ignore)
        check(rules.replaceAll(validating: [single, ignore]), "test gesture rules are valid")
        check(rules.extraMask & TrackpadGesture.threeDoubleTap.mask != 0, "recognize explicitly ignored double to suppress singles")
        let start = GestureActions.resolve(.threeTap, bundle: "test.app", store: rules)
        let finish = GestureActions.resolve(.threeDoubleTap, bundle: "test.app", store: rules)
        check(start.pair == .threeDoubleTap && finish.trigger == .threeDoubleTap, "excluded double must consume the first tap")
        let normal = GestureActions.resolve(.threeTap, bundle: "other.app", store: rules)
        let next = GestureActions.resolve(.threeDoubleTap, bundle: "other.app", store: rules)
        check(normal.pair == nil && next.trigger == .threeTap, "no extra delay or suppression outside excluded app")
    }
}
