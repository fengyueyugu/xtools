import SwiftUI

struct PermissionPanel: View {
    @ObservedObject var model: ToolModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("权限与签名").font(.title2.weight(.semibold))
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction).workbenchGlassButton(prominent: true)
            }
            row("辅助功能", detail: "菜单栏、手势动作、优先录入和划词复制", allowed: model.trusted, alreadyAsked: model.accessPromptIssued,
                request: model.requestAccessibility, settings: model.openAccessibilitySettings)
            Divider()
            row("屏幕录制", detail: "读取框选范围、窗口或主屏幕的像素", allowed: model.screenAllowed,
                request: { model.screenshots.requestScreenPermission(); model.refresh() }, settings: model.screenshots.openScreenSettings)
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                Text("当前运行副本").font(.headline)
                Text(model.identity.path).textSelection(.enabled)
                Text(model.identity.signer).foregroundStyle(.secondary).textSelection(.enabled)
                if !model.identity.certificateFingerprint.isEmpty {
                    Text("证书 SHA-256 前缀  " + model.identity.certificateFingerprint)
                        .font(.system(.caption,design:.monospaced)).foregroundStyle(.secondary)
                }
                if !model.identity.shortHash.isEmpty {
                    Text("v" + model.version + "  ·  构建 " + model.identity.shortHash)
                        .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                }
            }.padding(13).frame(maxWidth: .infinity, alignment: .leading).modifier(WorkbenchSurface(radius: 14))
            HStack {
                Spacer()
                Button("重新检查", action: model.refresh).workbenchGlassButton()
            }
        }.padding(26).frame(width: 487)
            .background { WorkbenchBackdrop().ignoresSafeArea() }
            .onAppear { model.refresh() }
    }

    private func row(_ title: String, detail: String, allowed: Bool, alreadyAsked: Bool = false, request: @escaping () -> Void, settings: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: allowed ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(allowed ? Color.teal : .secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(title + (allowed ? " · 已授权" : " · 待授权")).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(allowed || alreadyAsked ? "系统设置" : "申请" + title, action: allowed || alreadyAsked ? settings : request)
                .workbenchGlassButton()
        }
    }
}
