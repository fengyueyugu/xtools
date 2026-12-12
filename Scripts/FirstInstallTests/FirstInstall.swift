import AppKit

@main @MainActor struct FirstInstallTests {
    static func permissions() async throws {
        var ax = false, screen = true, prompts = 0
        let probe = PermissionProbe(accessibility: { ax }, screen: { screen }, prompt: { prompts += 1 })
        let model = ToolModel(permissions: probe)
        defer { model.stop() }
        model.refresh()
        precondition(!model.trusted && model.screenAllowed && prompts == 0)
        model.requestAccessibility()
        model.refresh() // A reset can leave the grant false both before and after.
        precondition(model.accessPromptIssued && prompts == 1 && model.screenAllowed)
        model.requestAccessibility()
        precondition(prompts == 2 && !model.trusted && model.screenAllowed)
        model.refreshOnActivation()
        ax = true
        try await Task.sleep(for: .milliseconds(650))
        precondition(model.trusted && !model.accessPromptIssued && model.screenAllowed)
        model.requestAccessibility()
        precondition(prompts == 2)
        var summaries = Set<String>()
        for grant in [true, false] {
            for capture in [true, false] {
                ax = grant
                screen = capture
                model.refresh()
                let status = model.permissionStatus
                precondition(model.trusted == grant && model.screenAllowed == capture)
                precondition(status.accessibility == (grant ? "辅助功能可用" : "辅助功能待授权"))
                precondition(status.capture == (capture ? "截图与录屏可用" : "截图与录屏待授权"))
                summaries.insert(status.capture + status.accessibility)
            }
        }
        precondition(summaries.count == 4 && prompts == 2)
        print("PASS: two independent grants, all four summaries, two manual requests, delayed refresh and no prompts from checks")
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try await permissions()
        status()
        try await sourceUpdates()
    }
}
