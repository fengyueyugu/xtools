// Run with App/GlassAppearance.swift and Fans/*.swift. No controller or hardware is started.
func options(_ mode: FanAuthorizationMode, installed: Bool = true, touchID: Bool = true,
             busy: Bool = false) -> FanAuthorizationOptions {
    FanAuthorizationOptions(mode: mode, installed: installed, touchIDAvailable: touchID, busy: busy)
}

let initial = options(.administrator, installed: false)
precondition(initial.canStart && !initial.canSelect(.administrator))
precondition(initial.canSelect(.touchID) && initial.canSelect(.remembered))
let expired = options(.administrator, touchID: false)
precondition(expired.canStart && expired.canSelect(.administrator), "旧组件失效后仍可卸载")
precondition(!expired.canSelect(.touchID) && expired.canSelect(.remembered))

let locked = options(.touchID, touchID: false)
precondition(!locked.canStart && locked.canSelect(.administrator), "指纹不可用时阻止新调节，保留撤销")
precondition(options(.touchID).canStart && !options(.touchID).canSelect(.touchID))
let remembered = options(.remembered, touchID: false)
precondition(remembered.canStart && remembered.canSelect(.administrator))
precondition(!remembered.canSelect(.touchID) && !remembered.canSelect(.remembered))
for mode in FanAuthorizationMode.allCases {
    let running = options(mode, busy: true)
    precondition(!running.canStart && !FanAuthorizationMode.allCases.contains(where: running.canSelect))
}
print("Fan authorization controls passed: opt-in, revocation, unavailable Touch ID, busy state")
