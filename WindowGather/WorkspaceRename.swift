import Foundation

private extension WorkspaceTemplate {
    func renamed(to name: String) -> Self {
        Self(id: id, name: name, apps: apps, layout: layout, preferredDisplayID: preferredDisplayID)
    }
}

extension WindowGatherController {
    func renameWorkspaceTemplate(_ id: UUID, to proposedName: String) throws {
        guard !isBusy else { throw WorkspaceTemplateError.storageFailed("正在调整窗口，请稍后重试。") }
        let name = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw WorkspaceTemplateError.emptyTemplateName }
        // The editor can remain open while another operation changes the list.
        reloadWorkspaceTemplates()
        if let workspaceError { throw WorkspaceTemplateError.storageFailed(workspaceError) }
        var next = workspaceTemplates
        guard let index = next.firstIndex(where: { $0.id == id }) else {
            throw WorkspaceTemplateError.storageFailed("该模板已被移除，请关闭后重新选择。")
        }
        if next.contains(where: { $0.id != id && $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == name.lowercased() }) {
            throw WorkspaceTemplateError.duplicateTemplateName(name)
        }
        next[index] = next[index].renamed(to: name)
        try replaceWorkspaceTemplates(next)

        // A retry preview can contain only the failed apps. Preserve that
        // subset, selected instances, launch choices and display override.
        if let preview = activeWorkspacePreview, preview.template.id == id {
            activeWorkspacePreview = WorkspaceRestorePlan(
                id: preview.id, template: preview.template.renamed(to: name),
                targetDisplay: preview.targetDisplay, displaySource: preview.displaySource,
                displayNotice: preview.displayNotice, items: preview.items
            )
        }
    }
}
