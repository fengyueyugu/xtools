import SwiftUI

struct VersionUpdatePanel: View {
    private struct Release: Identifiable {
        let id: String
        let title: String
        let detail: String
    }

    private static let releases = [
        Release(id: "0.1.40", title: "浮动栏布局按钮", detail: "修复平铺切换按钮在两种状态下的点击区域。"),
        Release(id: "0.1.39", title: "汇聚范围与多显示器", detail: "可选择目标显示器、铺满桌面或自定义区域。加入左右三等分和应用移除按钮，完成后自动收起工作台。"),
        Release(id: "0.1.38", title: "布局预设自动分配", detail: "切换布局预设时重新分配应用，保留手动拖放的位置。"),
        Release(id: "0.1.37", title: "补齐跨桌面窗口", detail: "先移入其他桌面的已确认窗口，再读取并调整尺寸。"),
        Release(id: "0.1.36", title: "汇聚可靠性与版本入口", detail: "改进窗口识别和跨桌面切换，增加分项结果与重试。工作台更新按钮和权限状态配色。"),
        Release(id: "0.1.35", title: "多分组与分区平铺", detail: "新增左右、上下和四等分布局，可拖动分割线并分配应用。各组使用独立浮动栏。"),
        Release(id: "0.1.34", title: "选择已有桌面", detail: "支持从显示器的已有桌面选择汇聚目标，也可创建空白桌面。"),
        Release(id: "0.1.30", title: "创建空白桌面", detail: "窗口汇聚可创建独立的 macOS 桌面作为目标。"),
        Release(id: "0.1.28", title: "窗口汇聚", detail: "将应用窗口集中到指定区域，通过顶部浮动栏切换。"),
        Release(id: "0.1.27", title: "工作台文字", detail: "提高原生玻璃表面上文字和状态提示的可读性。"),
        Release(id: "0.1.26", title: "截图工具栏与钉图", detail: "重画标注图标，支持圆形和椭圆边框，钉图可原位继续编辑。")
    ]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var updater: OnlineUpdateController
    let version: String

    private var history: [Release] {
        Self.releases.filter { $0.id.compare(version, options: .numeric) != .orderedDescending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 13) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("版本与更新").font(.title2.weight(.semibold))
                    Text("本机版本 v\(version) · \(updater.installPath)")
                        .font(.caption).workbenchSecondaryText().lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button(action: { updater.checkNow() }) {
                    HStack(spacing: 7) {
                        if updater.phase == .checking {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text(updater.phase == .checking ? "正在检查…" : "检查更新")
                    }
                }
                .workbenchActionButton(primary: true)
                .disabled(updater.phase == .checking)
            }
            if updater.phase != .idle {
                Label(updater.phase.label, systemImage: "info.circle.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(WorkbenchColors.success(for: scheme))
            }
            HStack(spacing: 18) {
                Toggle("自动检查更新", isOn: $updater.automaticChecksEnabled).toggleStyle(.checkbox)
                Toggle("空闲后自动安装更新", isOn: $updater.automaticallyUpdatesEnabled).toggleStyle(.checkbox)
            }
            .font(.callout)
            if case .readyToInstall = updater.phase {
                Button("立即安装并重新打开") {
                    _ = updater.installNow(forceIgnoreSessions: true)
                }
                .workbenchActionButton(primary: true)
            }
            Divider()
            Text("版本更新历史").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(history) { release in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 9) {
                                Text("v" + release.id).font(.system(.callout, design: .monospaced).weight(.semibold))
                                Text(release.title).font(.callout.weight(.semibold))
                            }
                            Text(release.detail).font(.callout).workbenchSecondaryText()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 280)
            HStack {
                Spacer()
                Button("关闭") { dismiss() }.workbenchActionButton().keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 530)
    }
}
