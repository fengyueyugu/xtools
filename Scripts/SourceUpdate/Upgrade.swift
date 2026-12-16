import AppKit
import SwiftUI

@main @MainActor struct UpgradeAssistant {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let dest = GitHubSourceUpdate.destination
        guard CommandLine.arguments.count == 2, let current = Bundle(url: dest),
              current.bundleIdentifier == GitHubSourceUpdate.bundleID,
              let version = current.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = Int(current.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") else {
            let alert = NSAlert()
            alert.messageText = "未找到本地源码版 XTools"
            alert.informativeText = "请确认应用位于 ~/Applications/XTools.app。首次安装请下载 XTools-Source.zip。"
            alert.runModal()
            return
        }
        let driver = GitHubSourceUpdate.driver(script: URL(fileURLWithPath: CommandLine.arguments[1]), requireClosed: true)
        let updater = OnlineUpdateController(currentVersion: version, currentBuild: build, installPath: dest.path, source: driver)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 474, height: 315),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "XTools 升级助手"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AssistantView(updater: updater))
        window.center()
        let delegate = AssistantDelegate(updater)
        window.delegate = delegate
        app.delegate = delegate
        if #available(macOS 14.0, *) {
            app.activate()
        } else {
            app.activate(ignoringOtherApps: true)
        }
        window.makeKeyAndOrderFront(nil)
        updater.checkNow()
        withExtendedLifetime((delegate, window, updater)) { app.run() }
    }
}

@MainActor private final class AssistantDelegate: NSObject, NSWindowDelegate, NSApplicationDelegate {
    let updater: OnlineUpdateController
    init(_ updater: OnlineUpdateController) { self.updater = updater }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if case .downloading = updater.phase { return false }
        return !updater.isApplying || updater.sourceInstalled
    }
    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if case .downloading = updater.phase { return .terminateCancel }
        return updater.isApplying && !updater.sourceInstalled ? .terminateCancel : .terminateNow
    }
}

private struct AssistantView: View {
    @ObservedObject var updater: OnlineUpdateController
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: "viewfinder").font(.title).foregroundStyle(.tint)
                Text("XTools").font(.title2.bold())
                Text("v" + updater.currentVersion).font(.body.monospacedDigit()).foregroundStyle(.secondary)
                if updater.phase.hasNewVersion && !updater.sourceInstalled {
                    Text("new").font(.caption.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 1).background(.blue, in: Capsule())
                }
            }
            Divider()
            Text(updater.sourceInstalled ? "更新完成，XTools 已重新打开。" : updater.sourceProgress ?? updater.phase.label)
                .font(.headline).fixedSize(horizontal: false, vertical: true)
            if let issue = updater.sourceIssue {
                Text(issue).foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Text("从 GitHub 下载源码并验证签名，在此 Mac 编译、备份并替换旧版。请先保存录屏和暂存架内容，完全退出旧版 XTools。临时签名升级后可能需要重新授权。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer()
            HStack {
                if updater.sourceInstalled {
                    Button("完成") { NSApp.terminate(nil) }.keyboardShortcut(.defaultAction)
                } else if case .updateAvailable(let version, _) = updater.phase {
                    Button("稍后") { NSApp.terminate(nil) }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("在线更新至 v" + version + " 并重新打开") { updater.updateFromSource() }
                        .buttonStyle(.borderedProminent)
                } else if updater.checkingDisabled {
                    ProgressView().controlSize(.small)
                    Text("请稍候…").font(.callout)
                } else {
                    Button("关闭") { NSApp.terminate(nil) }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("重新检查") { updater.checkNow() }
                }
            }
        }.padding(24).frame(width: 474, height: 315)
    }
}
