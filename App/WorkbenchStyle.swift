import SwiftUI

struct WorkbenchSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var radius: CGFloat = 16

    func body(content: Content) -> some View {
        content.background {
            if opaque { RoundedRectangle(cornerRadius: radius).fill(Color(nsColor: .controlBackgroundColor)) }
            else { RoundedRectangle(cornerRadius: radius).fill(.regularMaterial) }
        }
        .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(.primary.opacity(0.08), lineWidth: 1) }
    }
}

struct WorkbenchPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background { RoundedRectangle(cornerRadius:7).fill(.primary.opacity(hovered ? 0.045 : 0)) }
            .onHover { hovered = $0 }
            .opacity(configuration.isPressed ? 0.78 : 1)
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : 0.985)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: configuration.isPressed)
    }
}

struct WorkbenchBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct PermissionPanel: View {
    @ObservedObject var model: ToolModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack { Text("权限与签名").font(.title2.weight(.semibold)); Spacer(); Button("完成") { dismiss() }.keyboardShortcut(.defaultAction) }
            row("辅助功能", detail: "手势动作、优先录入和划词复制", allowed: model.trusted, alreadyAsked: model.accessPromptIssued,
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
            }
            HStack { Spacer(); Button("重新检查", action: model.refresh) }
        }.padding(26).frame(width: 487).onAppear { model.refresh() }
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
        }
    }
}
