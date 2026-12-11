import SwiftUI

struct OCRSettingsView: View {
    @ObservedObject var tool: ScreenshotTool
    @ObservedObject var hotKeys: ToolCommandHotKeys
    var inspect: ((ShortcutChord?) -> Void)? = nil

    private var boundChord: ShortcutChord? {
        hotKeys.bindings.first { $0.command == .recognizeRegion }?.chord
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsHero(symbol: "text.viewfinder", tint: FeatureTint.ocr, title: "屏幕 OCR",
                         caption: "框选屏幕上的任意区域，立即弹出可编辑的识别文字。全部在本机完成，不上传。",
                         shortcut: boundChord?.displayName) {
                Button(action: tool.captureTextArea) {
                    Label("框选识别", systemImage: "text.viewfinder").padding(.horizontal, 4)
                }
                .buttonStyle(.borderedProminent).tint(FeatureTint.ocr).controlSize(.large)
                .disabled(tool.busy)
                if let recent = tool.recent {
                    Button { tool.recognizeResult(recent) } label: {
                        Label("识别上次截图", systemImage: "doc.text.viewfinder")
                    }
                    .controlSize(.large).disabled(tool.busy)
                }
                if tool.busy { Button("取消", action: tool.cancel).controlSize(.large) }
            }

            if tool.needsPermission {
                VStack(alignment: .leading, spacing: 8) {
                    SettingsNotice(text: "OCR 需要「屏幕录制」权限读取选区画面。", tone: .orange, symbol: "lock.shield")
                    HStack(spacing: 8) {
                        Button("申请屏幕录制权限", action: tool.requestScreenPermission)
                        Button("打开系统设置", action: tool.openScreenSettings)
                    }.controlSize(.small)
                }
            }

            SettingsCard(title: "快捷键", caption: "在任意应用中按下即进入框选，识别结果复制后自动回到原应用。") {
                ToolCommandHotKeyRow(hotKeys: hotKeys, title: "框选识别", symbol: "text.viewfinder",
                                     command: .recognizeRegion)
            }

            SettingsCard(title: "识别能力") {
                SettingsRow(title: "语言", symbol: "character.book.closed") {
                    Text("简体中文 · 英文，可混排").font(.callout).foregroundStyle(.secondary)
                }
                SettingsDivider()
                SettingsRow(title: "引擎", symbol: "cpu") {
                    Text("Apple Vision 离线识别").font(.callout).foregroundStyle(.secondary)
                }
                SettingsDivider()
                SettingsRow(title: "选区", symbol: "rectangle.dashed") {
                    Text("支持跨显示器框选").font(.callout).foregroundStyle(.secondary)
                }
            }

            SettingsCard(title: "使用流程") {
                SettingsStep(index: 1, title: "框选文字区域", detail: "松开鼠标后结果窗口立即出现，先显示识别进度。")
                SettingsStep(index: 2, title: "校对与修改", detail: "识别完成后文字可直接编辑，字数实时更新。")
                SettingsStep(index: 3, title: "复制并返回", detail: "按 ↩ 复制到剪贴板并回到原来的应用，Esc 关闭。")
            }
        }
    }
}
