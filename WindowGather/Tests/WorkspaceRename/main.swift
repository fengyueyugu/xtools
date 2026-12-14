import Foundation

// Exercise the controller extension with real template storage, without
// installing desktop observers or inspecting the user's running applications.
@MainActor final class WindowGatherController {
    let store: WorkspaceTemplateStore
    var workspaceTemplates = [WorkspaceTemplate]()
    var activeWorkspacePreview: WorkspaceRestorePlan?
    var workspaceError: String?
    var isBusy = false

    init(_ store: WorkspaceTemplateStore) { self.store = store }

    func reloadWorkspaceTemplates() {
        do { workspaceTemplates = try store.load() }
        catch { workspaceError = error.localizedDescription }
    }

    func replaceWorkspaceTemplates(_ values: [WorkspaceTemplate]) throws {
        try store.replaceAll(values)
        workspaceTemplates = values
    }
}

try MainActor.assumeIsolated {
    let store = WorkspaceTemplateStore(directory: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
    let controller = WindowGatherController(store)
    let layout = WorkspaceLayoutSpec(mode: .tiled, preset: .columns, columns: [0.4], row: 0.5)
    let first = WorkspaceTemplate(name: "开发", apps: [
        .init(bundleID: "test.editor", displayName: "Editor", regionIndex: 1),
        .init(bundleID: "test.notes", displayName: "Notes", regionIndex: 0)
    ], layout: layout, preferredDisplayID: "fixture-display")
    let other = WorkspaceTemplate(name: "Other", apps: first.apps, layout: layout)
    try controller.replaceWorkspaceTemplates([first, other])
    var item = WorkspaceAppPlanItem(entry: first.apps[0], state: .running(pid: 33))
    item.selectedPID = 88
    let preview = WorkspaceRestorePlan(id: UUID(), template: first, targetDisplay: nil,
                                       displaySource: .userSelected, displayNotice: "fixture", items: [item])
    controller.activeWorkspacePreview = preview
    try controller.renameWorkspaceTemplate(first.id, to: "  新工作区 \n")
    let expected = WorkspaceTemplate(id: first.id, name: "新工作区", apps: first.apps,
                                     layout: layout, preferredDisplayID: first.preferredDisplayID)
    let stored = try store.load()
    precondition(stored == [expected, other] && stored == controller.workspaceTemplates)
    let updated = controller.activeWorkspacePreview
    precondition(updated?.template == expected && updated?.id == preview.id && updated?.items == preview.items)
    precondition(updated?.displayNotice == preview.displayNotice && updated?.displaySource == preview.displaySource)
    for (name, reason) in [("  ", WorkspaceTemplateError.emptyTemplateName), (" oTHER ", .duplicateTemplateName("oTHER"))] {
        do {
            try controller.renameWorkspaceTemplate(first.id, to: name)
            preconditionFailure("invalid name accepted")
        } catch let error as WorkspaceTemplateError { precondition(error == reason) }
        let unchanged = try store.load()
        precondition(unchanged == stored && controller.activeWorkspacePreview == updated)
    }
    try controller.renameWorkspaceTemplate(other.id, to: "会议")
    precondition(controller.activeWorkspacePreview == updated)
    print("PASS: rename retains ID, order, app layout, display and preview choices. Invalid names leave storage untouched.")
}
