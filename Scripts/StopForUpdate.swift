import AppKit

let installed = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
let allowedIDs = ["com.dockerun.xtools", "com.dockerun.xtools.staging", "com.dockerun.xtools.dev", "local.xtools.app"]
let processes = allowedIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
    .filter { $0.bundleURL?.standardizedFileURL == installed }
if CommandLine.arguments.contains("--require-closed") {
    if !processes.isEmpty {
        FileHandle.standardError.write(Data("请先保存内容，并完全退出旧版 XTools。\n".utf8))
        exit(9)
    }
    exit(0)
}
for process in processes { _ = process.terminate() }
let deadline = Date().addingTimeInterval(5)
while processes.contains(where: { !$0.isTerminated }) && Date() < deadline {
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}
if processes.contains(where: { !$0.isTerminated }) {
    FileHandle.standardError.write(Data("请退出正在运行的 XTools 后重试安装。\n".utf8))
    exit(1)
}
