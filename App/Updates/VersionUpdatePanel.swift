import SwiftUI

struct VersionUpdatePanel: View {
    private struct Release: Identifiable {
        let id: String
        let title: String
        let detail: String
    }

    private static let releases = [
        Release(id: "0.4.1", title: "跨版本系统兼容与架构重构", detail: "最低运行系统下探至 macOS 13.0 (Ventura)，同一套源码支持 macOS 13–27 SDK 无警告编译与平滑降级。低版本系统自动回退为原生毛玻璃、SCStream 截屏与兼容导航；无 Rust 环境可自动禁用触控板手势继续构建。完成 Core/Compatibility 与 App 领域分层重构，通用设置新增「系统兼容与构建能力」面板。"),
        Release(id: "0.3.3", title: "用户插件支持自定义 MP3 铃声", detail: "提醒类插件现可通过宿主安全选择本地 MP3、M4A、WAV、AIFF 或 CAF 音频作为自定义铃声，支持试听、删除和按规则分别绑定。到点由 XTools 后台原生播放并弹出悬浮停止面板，不受投屏暂停通知影响；需保持 XTools 运行且 Mac 未睡眠。"),
        Release(id: "0.3.2", title: "支持跨主版本在线升级", detail: "更新器可以识别 0.4.0、1.0.0、2.0.0 等正式版本，按主版本、次版本和修订号依次比较。保留原有签名校验和防降级检查。"),
        Release(id: "0.3.1", title: "用户插件与鼠标快捷菜单", detail: "从通用设置生成开发提示词，交给本机 AI Agent 制作并安装插件。插件可搜索、置顶、停用和卸载。「用户自定义」分组支持折叠。松开鼠标按键，在 4 秒内往返晃动 6 次可打开快捷菜单，按 Esc 取消框选。"),
        Release(id: "0.2.28", title: "修复玻璃窗口标题栏断层", detail: "手势测试和 Finder 文件传输结果窗口的背景现在覆盖标题栏，调整了窗口高度和内容间距。感谢 Anothers 提交修复。"),
        Release(id: "0.2.27", title: "同一应用的多组记录", detail: "同一应用在多个桌面留有记录时，优先恢复到本次实际退出的分组。多个分组匹配到同一进程时保留待归组记录，其他应用照常恢复。"),
        Release(id: "0.2.26", title: "应用重开后自动归组", detail: "退出后再打开应用，窗口会回到原桌面分组和分区。即使整组应用都已退出，位置也会保留。可在「管理分组」移除待归组的应用。"),
        Release(id: "0.2.25", title: "改进手动晃动识别", detail: "连续往返三次即可显示分组，不必等到松手。允许斜向和弧线偏移，识别时间延长至 2.6 秒。改进程序坞换屏后的窗口匹配。"),
        Release(id: "0.2.24", title: "晃动窗口加入分组", detail: "拖住窗口快速往返三次，松手后从右上角选择已有分组。窗口按目标组的布局最大化或放入第一分区。晃回原位也不会弹出划词复制。"),
        Release(id: "0.2.23", title: "减少划词复制误弹", detail: "输入文字时收起复制浮层，移动窗口、调整大小和迟到的选区通知不再触发划词。配置导出文件名带本地时间，恢复窗口分组时会核对同一应用的多个实例。"),
        Release(id: "0.2.22", title: "恢复仍在运行的无窗口应用", detail: "如果保存分组时某个应用仍在运行，但已关闭所有窗口，恢复时会保留它的切换按钮。其他成员可照常恢复。"),
        Release(id: "0.2.21", title: "暂存架有内容时关闭即收起", detail: "点关闭按钮或按 ⌘W 时，有内容的暂存架会收至当前屏幕右侧，点击计数图标即可展开。空架会直接关闭。"),
        Release(id: "0.2.20", title: "平铺避开程序坞", detail: "按目标屏幕实际可用边界调整窗口，兼顾底部和左右两侧的程序坞。切换桌面或屏幕布局后复查分组窗口，保留其他屏幕的可用空间。"),
        Release(id: "0.2.19", title: "按显示器组合记住分组", detail: "重启或重新连接屏幕后，按原桌面关联仍在运行的窗口。配置导出包含当前组合的分组，空模板列表默认不覆盖本机模板。工作区可重命名，保留原有手势和快捷键。"),
        Release(id: "0.2.18", title: "暂存架重启后恢复", detail: "放入暂存架的截图和 OCR 文字会保存在本机，可手动移除或清空。Finder 文件只记引用，清空不会删除原件。已保存的内容不再阻止在线升级。"),
        Release(id: "0.2.17", title: "多屏菜单栏与 Dock", detail: "修复外接显示器菜单栏中 XTools 图标空白、点击无响应的问题。关闭工作台后保留菜单栏图标，重新打开工作台时恢复 Dock 图标。"),
        Release(id: "0.2.13", title: "修复在线更新退出超时", detail: "安装器通过系统进程状态确认旧版是否已经退出，避免旧进程已结束却仍然等待。若有新实例启动，将保留现有安装。"),
        Release(id: "0.2.12", title: "安装失败后可重试", detail: "后台安装器会回报实际安装结果。如果仍有对话框或正在进行的任务阻止旧版退出，可以处理后再次更新。"),
        Release(id: "0.2.11", title: "在线更新重启修复", detail: "安装前自动收起版本与更新弹窗，使系统可以正常退出旧版。仍会等待截图、剪辑和电源管理等会话结束。"),
        Release(id: "0.2.10", title: "电源与休眠、手势和钉图修复", detail: "新增出行休眠体检、服务器常驻、内建屏黑屏与合盖管理。拔电和低电量时按设置退出常驻，黑屏前检查唤醒条件，更新等待电源会话结束。修正手势排除、同名状态栏图标和原图改写后钉图误判。"),
        Release(id: "0.2.6", title: "截图、暂存架与桌面操作", detail: "框选后直接钉图或入架，暂存架支持收至屏幕右侧、空格预览与再次钉图。截图、OCR、录屏开始时隐藏工作台。Finder 操作平铺，窗口汇聚铺满可用桌面。修复状态栏图标遗漏和点击，新增双指、三指、五指轻点双击与常用动作。"),
        Release(id: "0.2.5", title: "状态栏图标", detail: "侧栏、工作台、Dock 菜单和图标面板统一使用「状态栏图标」。在快捷操作中也可以用旧名称搜索。"),
        Release(id: "0.2.4", title: "优先使用系统双箭头", detail: "macOS 27 上，系统双箭头可用时会自动收起顶部备用按钮。XTools 双箭头统一朝左。"),
        Release(id: "0.2.3", title: "展开隐藏图标", detail: "工作台和 Dock 右键菜单统一使用「展开隐藏图标」。在快捷操作中搜索旧名称也能找到配置页。"),
        Release(id: "0.2.2", title: "菜单栏空间不足时的备用入口", detail: "图标被挤出时，屏幕顶部显示可拖动的备用按钮。可在「展开隐藏图标」中关闭或指定全局快捷键，也可从 Dock 右键菜单展开图标。"),
        Release(id: "0.2.1", title: "首次安装、菜单栏与在线更新", detail: "可直接重新申请权限，单独显示截图与辅助功能状态。为 macOS 26 增加紧凑双箭头及图标恢复。支持检查 GitHub 最新源码版，验签、本机编译并重启。"),
        Release(id: "0.1.69", title: "工作台版本入口", detail: "点击「通用设置」右侧的版本号可查看版本与更新。发现新版本时，版本号旁会显示 new 角标。"),
        Release(id: "0.1.67", title: "就地取字、快捷操作与可撤销工作区", detail: "工作台按 ⌘K 搜索操作，可固定常用项。截图支持图文校对入架，遮盖后旧版不可拖出。录屏可稍后继续剪辑。工作区可查看调整前后的位置，并在 30 秒内撤销。大图后台编码，按需提供 TIFF，隐藏面板减少采样。"),
        Release(id: "0.1.55", title: "界面重构、主题切换与风扇分档", detail: "将「屏幕截图」「录制视频」「屏幕 OCR」拆分为独立菜单并归位各自快捷键；新增浅色/深色/跟随系统外观切换；风扇控制新增低/中/高/最高/自定义五档；优化录制取景边框、金色拖拽剪辑时间轴、毛玻璃 OCR 弹窗与动态配色适配。"),
        Release(id: "0.1.51", title: "视频动态采集与临时架体验升级", detail: "修复录制视频空闲帧导致的静态画面与剪辑手柄跳动；临时架改用原生 AppKit 多文件拖拽并加入缩略图与单次点击关闭；OCR 框选释放后立即弹出可编辑文本框。"),
        Release(id: "0.1.45", title: "在线更新与发布管道", detail: "新增版本与更新管理、空闲安全自动安装守卫、动态发布通道与签名公证/Appcast 发布脚本。"),
        Release(id: "0.1.44", title: "区域录制视频与剪辑", detail: "支持单屏最长 60 秒 H.264 区域录制、录制中边框提示、起止区间裁剪与 MP4 导出。"),
        Release(id: "0.1.43", title: "全局动作热键与配置迁移", detail: "支持为常用内置动作绑定全局快捷键；新增配置导出、差异预览与可回滚的事务化导入。"),
        Release(id: "0.1.42", title: "屏幕 OCR、当前应用速查与临时架", detail: "新增离线 Apple Vision 框选取字、前台应用快捷键速查浮窗，以及承接截图与 Finder 文件的临时架。"),
        Release(id: "0.1.41", title: "工作区模板与布局恢复", detail: "窗口汇聚支持保存命名工作区模板，并在当前桌面预览、匹配与一键恢复窗口排布。"),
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
    private let identity = PermissionIdentity.current()

    private var history: [Release] {
        Self.releases.filter { $0.id.compare(version, options: .numeric) != .orderedDescending }
    }

    private var statusIcon: String {
        switch updater.phase {
        case .upToDate: "checkmark.circle.fill"
        case .offline: "wifi.slash"
        case .failed: "exclamationmark.triangle.fill"
        case .updateAvailable, .readyToInstall: "arrow.down.circle.fill"
        default: "info.circle"
        }
    }

    private var statusColor: Color {
        switch updater.phase {
        case .upToDate: WorkbenchColors.success(for: scheme)
        case .failed, .offline: WorkbenchColors.attention(for: scheme)
        default: .secondary
        }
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
                .disabled(updater.checkingDisabled)
            }
            if updater.phase != .idle {
                Label(updater.sourceProgress ?? updater.phase.label, systemImage: statusIcon)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(statusColor)
                if let checked = updater.lastChecked {
                    Text("上次成功检查 " + checked.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let issue = updater.sourceIssue {
                Label(issue, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if updater.canCheck {
                Toggle(updater.isSourceChannel ? "启动时和运行期间每 6 小时检查更新" : "启动时检查更新",
                       isOn: $updater.automaticChecksEnabled).toggleStyle(.checkbox).font(.callout)
            }
            if updater.isSourceChannel {
                if case .updateAvailable(let target, _) = updater.phase {
                    Button("在线更新至 v" + target + " 并重新打开") { updater.updateFromSource() }
                        .workbenchActionButton(primary: true)
                }
                Text("GitHub 源码版 · 点击更新后下载并验证来源，在本机编译后重启。需 Xcode、Python 3 和 Rust。")
                    .font(.caption).workbenchSecondaryText().fixedSize(horizontal: false, vertical: true)
            }
            if !updater.canCheck || updater.isSourceChannel {
                HStack {
                    Link("手动下载最新源码", destination: URL(string: "https://github.com/fengyueyugu/xtools/releases/latest")!)
                    Text("解压后运行 ./build.sh && ./Scripts/install.sh").textSelection(.enabled)
                }.font(.caption)
                if identity.isAdHoc {
                    Text("此副本使用临时签名，更新后如权限未生效，请打开「权限与签名」重新申请。")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            if case .readyToInstall = updater.phase {
                Toggle("空闲后自动安装更新", isOn: $updater.automaticallyUpdatesEnabled).toggleStyle(.checkbox)
                    .font(.callout)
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
            .frame(height: updater.isSourceChannel ? 204 : 260)
            HStack {
                Spacer()
                Button("关闭") { dismiss() }.workbenchActionButton().keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 530)
        .xtoolsOnChange(of: updater.isApplying, initial: true) { _, installing in
            if installing { dismiss() }
        }
    }
}
