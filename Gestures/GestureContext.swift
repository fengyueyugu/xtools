enum GestureCaptureMode { case actions, preview }

struct GestureContext {
    let appActive: Bool
    let windowVisible: Bool
    let windowKey: Bool
    let miniaturized: Bool

    var testHasFocus: Bool { appActive && windowVisible && windowKey && !miniaturized }

    func mode(enabled: Bool, suspended: Bool, testPaused: Bool) -> GestureCaptureMode? {
        if suspended { return nil }
        if testHasFocus { return testPaused ? nil : .preview }
        return enabled ? .actions : nil
    }
}
