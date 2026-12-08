import AppKit
import Carbon

@main
final class BridgeHarness: NSObject, NSApplicationDelegate {
    private var requests = FinderIncomingRequests()
    private lazy var peer = FinderPeer(host: Bundle.main.bundleURL, extensionName: "Trusted.app")

    func application(_ app: NSApplication, open urls: [URL]) {
        let token = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(keySenderAuditTokenAttr))?.data
        let trusted = token.map { peer?.accepts(token: $0) == true } ?? false
        var count = -1
        if trusted, let delivered = FinderBridge.eventURL(NSAppleEventManager.shared().currentAppleEvent, matching: urls),
           var parts = URLComponents(url: delivered, resolvingAgainstBaseURL: false) {
            parts.scheme = FinderRequest.scheme
            count = (try? requests.consume(parts.url!)?.urls.count) ?? 0
        }
        let output = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("receipt")
        try! Data("\(trusted) \(count)".utf8).write(to: output, options: .atomic)
        if !trusted { NSApp.terminate(nil) }
    }

    static func main() throws {
        if CommandLine.arguments.count == 3 {
            let root = URL(fileURLWithPath: CommandLine.arguments[1])
            let count = Int(CommandLine.arguments[2])!
            guard let suite = Bundle.main.object(forInfoDictionaryKey: "XToolsFixturePreferences") as? String,
                  FinderMenuPreferences.refresh(suite: suite) == [FinderCommand.newText.rawValue] else {
                fputs("Sandbox did not see the host's menu checkboxes.\n", stderr)
                exit(1)
            }
            let urls = (0..<count).map { URL(fileURLWithPath: "/tmp/中文 🐱/#-?-\($0)") }
            let address = try FinderBridge.address(for: FinderRequest(command: .copyPaths, urls: urls))
            var parts = URLComponents(url: address, resolvingAgainstBaseURL: false)!
            parts.scheme = "xtools-bridge-qa"
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            NSWorkspace.shared.open([parts.url!], withApplicationAt: root.appendingPathComponent("Receiver.app"),
                                    configuration: config) { _, error in
                if let error { fputs(error.localizedDescription, stderr); exit(1) }
            }
            // The real Finder host keeps the extension alive throughout Launch Services delivery.
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            return
        }
        let app = NSApplication.shared
        let handler = BridgeHarness()
        app.setActivationPolicy(.prohibited)
        app.delegate = handler
        _ = Timer.scheduledTimer(withTimeInterval: 40, repeats: false) { _ in NSApp.terminate(nil) }
        withExtendedLifetime(handler) { app.run() }
    }
}
