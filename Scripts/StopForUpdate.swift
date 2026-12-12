import AppKit
import ApplicationServices

let installed = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
let allowedIDs = ["com.dockerun.xtools", "com.dockerun.xtools.staging", "com.dockerun.xtools.dev", "local.xtools.app"]
// A child of the application being stopped can keep a stale AppKit
// NSRunningApplication even after launchd has reaped the parent. Signal 0
// checks existence without sending a signal. Only ESRCH proves absence.
func exists(_ pid: pid_t) -> Bool {
    guard pid > 0 else { return false }
    return Darwin.kill(pid, 0) == 0 || errno != ESRCH
}

func runningCopies() -> [NSRunningApplication] {
    allowedIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
        .filter { $0.bundleURL?.standardizedFileURL == installed && exists($0.processIdentifier) }
}

let processes = runningCopies()
let originalPIDs = processes.map(\.processIdentifier)
if CommandLine.arguments.contains("--require-closed") {
    if !processes.isEmpty {
        FileHandle.standardError.write(Data("请先保存内容，并完全退出旧版 XTools。\n".utf8))
        exit(9)
    }
    exit(0)
}
// Before 0.2.11, a version sheet could swallow the normal quit Apple event
// before applicationShouldTerminate ran. Close only that exact progress sheet,
// never a save/permission dialog. No prompting, force quit, or session bypass.
func dismissLegacyProgress(_ app: NSRunningApplication, version: String) {
    guard AXIsProcessTrusted() else { return }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.3)
    func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
        return result
    }
    func children(_ element: AXUIElement) -> [AXUIElement] {
        value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
    func contains(_ element: AXUIElement, _ text: String) -> Bool {
        [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute].contains {
            value(element, $0) as? String == text
        }
    }
    let windows = value(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
    let sheets = windows.flatMap(children).filter { value($0, kAXRoleAttribute) as? String == kAXSheetRole }
    guard sheets.count == 1, let sheet = sheets.first else { return }
    var items = children(sheet)
    for _ in 0..<5 {
        guard items.count <= 128 else { return }
        let labels = items.filter { value($0, kAXRoleAttribute) as? String == kAXStaticTextRole }
        if labels.contains(where: { contains($0, "版本与更新") }),
           labels.contains(where: { contains($0, "正在安装 v\(version) 并重新打开…") }) {
            let close = items.filter { value($0, kAXRoleAttribute) as? String == kAXButtonRole && contains($0, "关闭") }
            if close.count == 1, AXUIElementPerformAction(close[0], kAXPressAction as CFString) == .success {
                let deadline = Date().addingTimeInterval(1)
                while Date() < deadline && windows.flatMap(children).contains(where: { CFEqual($0, sheet) }) {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                }
            }
            return
        }
        let next = items.filter {
            let role = value($0, kAXRoleAttribute) as? String
            return role == kAXGroupRole || role == kAXSplitGroupRole
        }.flatMap(children)
        guard !next.isEmpty else { return }
        items.removeAll { value($0, kAXRoleAttribute) as? String == kAXGroupRole }
        items += next
    }
}

for process in processes {
    if CommandLine.arguments.count == 4, CommandLine.arguments[2] == "--online-version" {
        dismissLegacyProgress(process, version: CommandLine.arguments[3])
    }
    _ = process.terminate()
}
let deadline = Date().addingTimeInterval(5)
while originalPIDs.contains(where: exists) && Date() < deadline {
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}
if originalPIDs.contains(where: exists) || !runningCopies().isEmpty {
    FileHandle.standardError.write(Data("请退出正在运行的 XTools 后重试安装。\n".utf8))
    exit(1)
}
