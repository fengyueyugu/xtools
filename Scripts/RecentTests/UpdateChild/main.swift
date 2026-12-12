import AppKit

// Reproduce the actual owner/child relationship. A separate test runner
// launching the stopper doesn't exercise AppKit's stale parent application.
final class Fixture: NSObject, NSApplicationDelegate {
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    func applicationDidFinishLaunching(_ notification: Notification) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = ["-c", """
            /usr/bin/xcrun swift "$1" "$2" --online-version 0.2.12 >"$3/stop.log" 2>&1
            echo $? >"$3/result"
            """, "fixture", CommandLine.arguments[2], Bundle.main.bundlePath, root.path]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try! task.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { NSApp.terminate(nil) }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        try! Data("approved".utf8).write(to: root.appendingPathComponent("reply"))
        return .terminateNow
    }
}
let app = NSApplication.shared
let fixture = Fixture()
app.delegate = fixture
app.run()
