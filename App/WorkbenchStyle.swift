import SwiftUI

struct PermissionPanel: View {
    @ObservedObject var model: ToolModel
    @ObservedObject private var screenshots: ScreenshotTool

    init(model: ToolModel) {
        self.model = model
        self.screenshots = model.screenshots
    }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("权限与签名").font(.title2.weight(.semibold))
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction).workbenchGlassButton(prominent: true)
            }
            row("辅助功能", detail: "手势、窗口控制、划词和展开其他应用的菜单栏图标", allowed: model.trusted,
                alreadyAsked: model.accessPromptIssued, path: "辅助功能",
                request: model.requestAccessibility, settings: model.openAccessibilitySettings)
            Divider()
            row("截图与录屏", detail: "框选截图、短录屏及从屏幕取字", allowed: model.screenAllowed,
                alreadyAsked: screenshots.requestedScreenAccess, path: "屏幕与系统音频录制（或屏幕录制）",
                request: { screenshots.requestScreenPermission(); model.refreshOnActivation() }, settings: screenshots.openScreenSettings)
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                Text("当前运行副本").font(.headline)
                Text(model.identity.path).textSelection(.enabled)
                Text(model.identity.signer).workbenchSecondaryText().textSelection(.enabled)
                if !model.identity.certificateFingerprint.isEmpty {
                    Text("证书 SHA-256 前缀  " + model.identity.certificateFingerprint)
                        .font(.system(.caption,design:.monospaced)).workbenchSecondaryText()
                }
                if !model.identity.shortHash.isEmpty {
                    Text("v" + model.version + "  ·  构建 " + model.identity.shortHash)
                        .font(.system(.caption, design: .monospaced)).workbenchSecondaryText()
                }
            }.padding(13).frame(maxWidth: .infinity, alignment: .leading).modifier(WorkbenchSurface(radius: 14))
            HStack {
                Spacer()
                Button("重新检查", action: model.refresh).workbenchGlassButton()
            }
        }.padding(24).frame(width: 540)
            .background { WorkbenchBackdrop().ignoresSafeArea() }
            .onAppear { model.refresh() }
    }

    private func row(_ title: String, detail: String, allowed: Bool, alreadyAsked: Bool, path: String,
                     request: @escaping () -> Void, settings: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Label(title + (allowed ? " · 已授权" : " · 待授权"),
                      systemImage: allowed ? "checkmark.circle.fill" : "lock.circle")
                    .font(.headline).foregroundStyle(allowed ? Color.teal : .primary)
                Spacer()
                if !allowed {
                    Button(alreadyAsked ? "重新申请" : "申请" + title, action: request)
                        .workbenchGlassButton(prominent: true)
                        .accessibilityLabel((alreadyAsked ? "重新申请" : "申请") + title)
                }
                Button("打开系统设置", action: settings).workbenchGlassButton()
                    .accessibilityLabel("打开" + title + "系统设置")
            }
            Text(detail).font(.callout).workbenchSecondaryText()
            if !allowed {
                Text("如未出现弹窗，请到「系统设置 → 隐私与安全性 → \(path)」打开 XTools。返回后会自动检查。")
                    .font(.caption).workbenchSecondaryText().fixedSize(horizontal: false, vertical: true)
                if model.identity.isAdHoc {
                    Text("此副本为临时签名。若升级后开关已开但未生效，请核对下方路径，仅移除这一项的旧副本，再点「重新申请」。")
                        .font(.caption).workbenchSecondaryText().fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
