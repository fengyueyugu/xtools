import AppKit
import ApplicationServices
import Foundation

// LaunchServices can start a read-only diagnostic instance of the signed app for release verification.
if CommandLine.arguments.dropFirst().elementsEqual(["--access-status"]) {
    let identity = PermissionIdentity.current()
    let report: [String: Any] = [
        "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        "path": identity.path, "certificate": identity.certificateFingerprint, "buildHash": identity.shortHash,
        "accessibility": AXIsProcessTrusted(), "screenRecording": CGPreflightScreenCaptureAccess()
    ]
    if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) {
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([10]))
    }
    exit(0)
}

MainActor.assumeIsolated {
    let preflightTx = ConfigurationMigrationTransaction(adapters: ConfigurationAdapters())
    _ = preflightTx.recoverBeforeLaunch()
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
