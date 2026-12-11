import SwiftUI

/// Settings page for region video recording. Lives in the capture module; depends only on SwiftUI primitives.
struct RecordingSettingsView: View {
    @ObservedObject var tool: ScreenshotTool
    @ObservedObject private var recorder: ShortRecordingController
    var inspect: ((ShortcutChord?) -> Void)? = nil

    init(tool: ScreenshotTool, inspect: ((ShortcutChord?) -> Void)? = nil) {
        self.tool = tool
        self.inspect = inspect
        _recorder = ObservedObject(wrappedValue: tool.shortRecording)
    }

    private var isRecording: Bool { recorder.state == .recording || recorder.state == .preparing }
    private var isReviewing: Bool {
        if case .review = recorder.state { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsHero(symbol: "record.circle", tint: FeatureTint.recording, title: "录制视频",
                         caption: "框选单块屏幕内的区域录制视频，录制中红框始终标出范围，结束后可拖拽剪辑再保存。",
                         shortcut: tool.recordingHotKey?.displayName) {
                if isRecording {
                    Button { recorder.stop(reason: .userRequested) } label: {
                        Label(String(format: "停止录制 · %.0f 秒", recorder.elapsedSeconds), systemImage: "stop.fill")
                            .monospacedDigit().padding(.horizontal, 4)
                    }
                    .buttonStyle(.borderedProminent).tint(FeatureTint.recording).controlSize(.large)
                } else if isReviewing || recorder.state == .finalizing {
                    Button(action: tool.startShortRecording) {
                        Label("打开剪辑面板", systemImage: "scissors").padding(.horizontal, 4)
                    }
                    .buttonStyle(.borderedProminent).tint(FeatureTint.recording).controlSize(.large)
                } else {
                    Button(action: tool.startShortRecording) {
                        Label("开始录制", systemImage: "record.circle").padding(.horizontal, 4)
                    }
                    .buttonStyle(.borderedProminent).tint(FeatureTint.recording).controlSize(.large)
                    .disabled(tool.busy)
                }
            }

            if tool.needsPermission {
                VStack(alignment: .leading, spacing: 8) {
                    SettingsNotice(text: "录制视频需要「屏幕录制」权限。", tone: .orange, symbol: "lock.shield")
                    HStack(spacing: 8) {
                        Button("申请屏幕录制权限", action: tool.requestScreenPermission)
                        Button("打开系统设置", action: tool.openScreenSettings)
                    }.controlSize(.small)
                }
            } else if let message = recorder.statusMessage, !message.isEmpty {
                SettingsNotice(text: message)
            }

            SettingsCard(title: "快捷键", caption: "按一次开始框选录制；录制中再按一次立即停止。") {
                SettingsRow(title: "开始 / 停止录制", symbol: "record.circle") {
                    HStack(spacing: 6) {
                        ShortcutRecorder(chord: Binding(get: { tool.recordingHotKey }, set: { tool.setRecordingHotKey($0) }))
                            .frame(width: 170)
                        if let chord = tool.recordingHotKey, !tool.recordingHotKeyIsActive {
                            Button("重试") { tool.setRecordingHotKey(chord) }.controlSize(.small)
                        }
                        if tool.recordingHotKey != nil {
                            Button("清除") { tool.setRecordingHotKey(nil) }.controlSize(.small)
                        }
                    }
                }
                if !tool.recordingHotKeyError.isEmpty {
                    HStack(spacing: 8) {
                        Text(tool.recordingHotKeyError).font(.caption).foregroundStyle(.orange)
                        if let rejected = tool.rejectedRecordingShortcut, let inspect {
                            Button("查看占用 " + rejected.displayName) { inspect(rejected) }
                                .buttonStyle(.link).font(.caption)
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 6)
                }
            }

            SettingsCard(title: "录制规格") {
                spec("选区", "单块显示器内的任意矩形区域", "rectangle.dashed")
                SettingsDivider()
                spec("画质", "H.264 · 最高 1920 × 1080 · 30 fps", "sparkles.tv")
                SettingsDivider()
                spec("时长", "最长 60 秒，到时自动停止", "timer")
                SettingsDivider()
                spec("声音", "不录制音频", "speaker.slash")
                SettingsDivider()
                spec("隐私", "范围红框与 XTools 自身窗口不会出现在视频中", "eye.slash")
            }

            SettingsCard(title: "录制流程") {
                SettingsStep(index: 1, title: "框选区域", detail: "拖出要录制的范围，松开鼠标即开始。")
                SettingsStep(index: 2, title: "正常操作", detail: "滚动、点击、切换页面都会被连续记录，红框提示录制范围。")
                SettingsStep(index: 3, title: "剪辑并保存", detail: "停止后在剪辑面板中拖动起止手柄，预览无误后保存为 MP4。")
            }
        }
    }

    private func spec(_ title: String, _ value: String, _ symbol: String) -> some View {
        SettingsRow(title: title, symbol: symbol) {
            Text(value).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
    }
}
