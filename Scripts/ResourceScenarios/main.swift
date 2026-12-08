// A separate, nonactivating profile fixture. No hardware writes or desktop input events.
import AppKit
import SwiftUI

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let scenario = CommandLine.arguments[1]
let preview = GesturePreview()
let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 700, height: 480),
                      styleMask: .borderless, backing: .buffered, defer: false)
window.alphaValue = 0
window.ignoresMouseEvents = true
window.isReleasedWhenClosed = false

@MainActor final class Harness {
    var timer: Timer?
    var pipe: Pipe?
    var process: Process?
    var frames = 0
    var observing = false

    func reply(_ text: String) { print(text); fflush(stdout) }

    @MainActor func show<V: View>(_ view: V) {
        let host = NSHostingView(rootView: view)
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
    }

    @MainActor func start() {
        switch scenario {
        case "idle", "preview":
            let touch = Process(), input = Pipe()
            touch.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/XToolsTouch")
            touch.arguments = scenario == "preview" ? ["--preview", "--interval", "0.5"] : ["--interval", "0.5", "--patterns", "0"]
            touch.standardInput = input
            // Never accumulate the user's contact data. The reproducible UI workload
            // below renders four generated contacts at the shipping preview frame cap.
            touch.standardOutput = FileHandle.nullDevice
            do { try touch.run() } catch { reply("ERROR \(error)"); return }
            pipe=input; process=touch
            if scenario == "idle" { reply("ACTIVE"); return }
            show(GestureTestView(model:preview))
            timer = Timer.scheduledTimer(withTimeInterval:1.0/30, repeats:true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.frames += 1
                    let y = 0.5 + sin(Double(self.frames)/15) * 0.08
                    preview.points = [0.2, 0.4, 0.6, 0.8].map { CGPoint(x:$0,y:y) }
                    preview.update(.none, progress:2, stamp:ProcessInfo.processInfo.systemUptime, interval:0.5)
                    window.contentView?.displayIfNeeded()
                }
            }
            reply("ACTIVE")
        case "fan":
            show(FanControlView())
            FanController.shared.observe()
            observing = true
            timer = Timer.scheduledTimer(withTimeInterval:0.05, repeats:true) { [weak self] timer in
                MainActor.assumeIsolated {
                    if let sample = FanController.shared.snapshot {
                        self?.reply("ACTIVE \(sample.fans.count)")
                        timer.invalidate()
                    } else if let error = FanController.shared.readError {
                        self?.reply("ERROR \(error)"); timer.invalidate()
                    }
                }
            }
        case "index":
            let map = ShortcutKeyMap(), running = ShortcutInventory.running()
            DispatchQueue.global(qos:.utility).async {
                let result = ShortcutInventory.scan(map:map, running:running, trusted:false, scope:.all)
                DispatchQueue.main.async { self.reply("DONE \(result.appNames.count) \(result.facts.count)") }
            }
        default: reply("ERROR Invalid scenario")
        }
    }

    @MainActor func stop() {
        timer?.invalidate(); timer=nil
        try? pipe?.fileHandleForWriting.close(); pipe=nil
        if observing { FanController.shared.stopObserving(); observing=false }
        window.orderOut(nil); window.contentView=nil
        reply("STOPPED \(frames)")
    }
}

let harness = MainActor.assumeIsolated { Harness() }
let io = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: .main)
io.setEventHandler {
    MainActor.assumeIsolated {
        var byte: UInt8 = 0
        guard Darwin.read(STDIN_FILENO, &byte, 1) == 1 else {
            harness.stop(); NSApp.terminate(nil); return
        }
        if byte == 103 { harness.start() } // g
        if byte == 115 { harness.stop() }  // s
    }
}
io.resume()
DispatchQueue.main.async { harness.reply("READY") }
app.run()
