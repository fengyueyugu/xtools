import AppKit
import SwiftUI

struct ScreenshotSettingsView: View {
    @ObservedObject var tool: ScreenshotTool
    var inspect: ((ShortcutChord?) -> Void)? = nil
    var openShelf: (() -> Void)? = nil
    /// Extra hotkey rows owned by the host (for example "重复上次截图"), rendered inside the shortcut card.
    var extraShortcuts: AnyView? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsHero(symbol: "camera.viewfinder", tint: FeatureTint.capture, title: "屏幕截图",
                         caption: "框选后直接标注，复制、保存、钉在屏幕上或放入暂存架。",
                         shortcut: tool.hotKey?.displayName) {
                Button(action: tool.capture) {
                    Label("开始截图", systemImage: "camera.viewfinder").padding(.horizontal, 4)
                }
                .buttonStyle(.borderedProminent).tint(FeatureTint.capture).controlSize(.large)
                .disabled(tool.busy)
                Button(action: tool.captureScrollingArea) {
                    Label("滚动长截图", systemImage: "rectangle.expand.vertical")
                }
                .controlSize(.large).disabled(tool.busy)
                if tool.busy { Button("取消", action: tool.cancel).controlSize(.large) }
            } footer: {
                quickLinks
            }

            if tool.needsPermission {
                VStack(alignment: .leading, spacing: 8) {
                    SettingsNotice(text: "截图需要「屏幕录制」权限。", tone: .orange, symbol: "lock.shield")
                    HStack(spacing: 8) {
                        Button("申请屏幕录制权限", action: tool.requestScreenPermission)
                        Button("打开系统设置", action: tool.openScreenSettings)
                    }.controlSize(.small)
                }
            } else if !tool.status.isEmpty {
                SettingsNotice(text: tool.status)
            }

            SettingsCard(title: "快捷键", caption: "在任意应用中直接触发，无需切回 XTools。") {
                SettingsRow(title: "开始截图", symbol: "camera.viewfinder") {
                    HStack(spacing: 6) {
                        ShortcutRecorder(chord: Binding(get: { tool.hotKey }, set: { tool.setHotKey($0) }))
                            .frame(width: 170)
                        if let chord = tool.hotKey, !tool.hotKeyIsActive {
                            Button("重试") { tool.setHotKey(chord) }.controlSize(.small)
                        }
                        if tool.hotKey != nil {
                            Button("清除") { tool.setHotKey(nil) }.controlSize(.small)
                        }
                    }
                }.shortcutDestination("capture.shortcut")
                if !tool.hotKeyError.isEmpty {
                    HStack(spacing: 8) {
                        Text(tool.hotKeyError).font(.caption).foregroundStyle(.orange)
                        if let rejected = tool.rejectedShortcut, let inspect {
                            Button("查看占用 " + rejected.displayName) { inspect(rejected) }
                                .buttonStyle(.link).font(.caption)
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 6)
                }
                if let extraShortcuts {
                    SettingsDivider()
                    extraShortcuts
                }
            }

            SettingsCard(title: "截取方式") {
                SettingsRow(title: "默认范围") {
                    Picker("默认范围", selection: $tool.mode) {
                        ForEach(CaptureMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                SettingsDivider()
                if tool.mode.usesSelection {
                    SettingsRow(title: "完成后",
                                caption: tool.mode == .scroll ? "手动滚动并自动拼接，再复制或保存。" : "进入标注，再选择复制、保存或钉图。") {
                        EmptyView()
                    }
                } else {
                    SettingsRow(title: "完成后") {
                        Picker("完成后", selection: $tool.clipboard) {
                            Text("保存文件").tag(false)
                            Text("复制到剪贴板").tag(true)
                        }
                        .labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                }
                SettingsDivider()
                SettingsRow(title: "保存位置", caption: tool.directory.path) {
                    HStack(spacing: 6) {
                        Button("打开") { tool.openDirectory() }
                        Button("更改…", action: tool.chooseFolder)
                    }.controlSize(.small)
                }
                if tool.mode.usesSelection || !tool.clipboard {
                    SettingsDivider()
                    SettingsRow(title: "文件格式") {
                        Picker("文件格式", selection: $tool.format) {
                            ForEach(["png", "jpg", "tiff"], id: \.self) { Text($0.uppercased()).tag($0) }
                        }
                        .labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                }
                SettingsDivider()
                SettingsRow(title: "延时") {
                    Picker("延时", selection: $tool.delay) {
                        ForEach([0, 3, 5, 10], id: \.self) { Text($0 == 0 ? "立即" : "\($0) 秒").tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
            }

            if tool.recent != nil || tool.lastRegion != nil {
                SettingsCard(title: "当前会话") {
                    SettingsRow(title: "上次截图与选区", caption: "清除后不影响钉图、暂存架或已保存文件。", symbol: "photo") {
                        Button("清除", action: tool.clearRecent).disabled(tool.busy)
                    }
                }
            }
            SettingsCard(title: "反馈") {
                SettingsRow(title: "截图后显示结果卡", caption: "可拖动缩略图到其他应用，或继续钉图、放入暂存架。") {
                    Toggle("", isOn: $tool.showsResultCard).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                SettingsDivider()
                SettingsRow(title: "播放快门声") {
                    Toggle("", isOn: $tool.sound).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                if tool.mode == .window {
                    SettingsDivider()
                    SettingsRow(title: "保留窗口阴影") {
                        Toggle("", isOn: $tool.shadow).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                }
                if tool.mode == .display {
                    SettingsDivider()
                    SettingsRow(title: "包含鼠标指针") {
                        Toggle("", isOn: $tool.cursor).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                }
            }
        }
    }

    @ViewBuilder private var quickLinks: some View {
        let hasHistory = tool.lastRegion != nil || tool.recent != nil || tool.pinnedCount > 0
        if hasHistory || openShelf != nil {
            HStack(spacing: 14) {
                if tool.lastRegion != nil {
                    Button(action: tool.repeatArea) { Label("重复上次选区", systemImage: "arrow.counterclockwise") }
                        .disabled(tool.busy)
                }
                if tool.recent != nil {
                    Button(action: tool.showRecentResult) { Label("上次截图", systemImage: "photo") }
                        .disabled(tool.busy)
                }
                if tool.recent?.availableFile != nil {
                    Button(action: tool.showSavedCapture) { Label("在 Finder 中显示", systemImage: "folder") }
                        .disabled(tool.busy)
                }
                if tool.pinnedCount > 0 {
                    Button(action: { tool.closePins(asking: true) }) { Label("关闭 \(tool.pinnedCount) 张钉图", systemImage: "pin.slash") }
                }
                if let openShelf {
                    Button(action: openShelf) { Label("暂存架", systemImage: "tray.full") }
                }
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
    }
}
