let front = GestureContext(appActive: true, windowVisible: true, windowKey: true, miniaturized: false)
let browser = GestureContext(appActive: false, windowVisible: true, windowKey: false, miniaturized: false)
let sibling = GestureContext(appActive: true, windowVisible: true, windowKey: false, miniaturized: false)
let minimized = GestureContext(appActive: true, windowVisible: true, windowKey: true, miniaturized: true)
let closed = GestureContext(appActive: true, windowVisible: false, windowKey: false, miniaturized: false)
for enabled in [false, true] {
    let routes = [front, browser, front, minimized, sibling, front, closed].map {
        $0.mode(enabled: enabled, suspended: false, testPaused: false)
    }
    let away: GestureCaptureMode? = enabled ? .actions : nil
    precondition(routes == [.preview, away, .preview, away, away, .preview, away])
    precondition(front.mode(enabled: enabled, suspended: false, testPaused: true) == nil)
    precondition(browser.mode(enabled: enabled, suspended: false, testPaused: true) == away)
    precondition(front.mode(enabled: enabled, suspended: true, testPaused: false) == nil)
}
print("Foreground, background, minimize, pause and return-to-preview routing passed")
let wakeRoute = [
    front.mode(enabled:true,suspended:true,testPaused:false), // willSleep → idle
    front.mode(enabled:true,suspended:false,testPaused:false), // didWake with test window key
    browser.mode(enabled:true,suspended:false,testPaused:false),
    browser.mode(enabled:true,suspended:true,testPaused:false), // session inactive
    browser.mode(enabled:true,suspended:false,testPaused:false)
]
precondition(wakeRoute == [nil,.preview,.actions,nil,.actions])
print("Simulated sleep, wake and session reactivation respected current focus")
