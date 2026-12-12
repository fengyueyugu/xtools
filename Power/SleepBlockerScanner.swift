import AppKit
import Foundation
import IOKit.pwr_mgt

enum SleepBlockerScanner {
    static let blockingAssertionTypes: Set<String> = [
        "PreventUserIdleSystemSleep",
        "PreventSystemSleep",
        "PreventUserIdleDisplaySleep",
        "NoIdleSleepAssertion",
        "NoDisplaySleepAssertion",
    ]

    /// Core macOS daemons that must never be terminated by users.
    static let systemProcessNames: Set<String> = [
        "powerd",
        "WindowServer",
        "loginwindow",
        "kernel_task",
        "launchd",
        "backupd",
        "backupd-helper",
        "mds",
        "mds_stores",
        "coreaudiod",
        "bluetoothd",
        "apsd",
        "UserEventAgent",
        "softwareupdated",
        "cloudd",
        "nsurlsessiond",
        "sharingd",
        "AirPlayXPCHelper",
        "hidd",
        "distnoted",
    ]

    struct ScanResult: Equatable, Sendable {
        let userBlockers: [SleepBlockerItem]
        let systemBlockers: [SleepBlockerItem]
    }

    @MainActor
    static func scanCurrent(excludingPID: Int32 = ProcessInfo.processInfo.processIdentifier) -> ScanResult {
        var unmanaged: Unmanaged<CFDictionary>?
        let kr = IOPMCopyAssertionsByProcess(&unmanaged)
        guard kr == kIOReturnSuccess,
              let rawDict = unmanaged?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else {
            return ScanResult(userBlockers: [], systemBlockers: [])
        }

        let runningApps = Dictionary(
            NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var userList: [SleepBlockerItem] = []
        var sysList: [SleepBlockerItem] = []

        for (pidNum, assertions) in rawDict {
            let pid = pidNum.int32Value
            if pid == excludingPID { continue }
            for entry in assertions {
                guard let assertType = entry[kIOPMAssertionTypeKey as String] as? String,
                      blockingAssertionTypes.contains(assertType) else {
                    continue
                }
                let assertName = (entry[kIOPMAssertionNameKey as String] as? String) ?? ""
                let procName = (entry["Process Name"] as? String)
                    ?? runningApps[pid]?.localizedName
                    ?? "PID \(pid)"
                let app = runningApps[pid]
                let bundleID = app?.bundleIdentifier
                let displayName = app?.localizedName ?? procName
                let isSys = classifyAsSystem(
                    pid: pid,
                    processName: procName,
                    bundleID: bundleID,
                    app: app
                )
                let item = SleepBlockerItem(
                    pid: pid,
                    processName: procName,
                    displayName: displayName,
                    bundleIdentifier: bundleID,
                    assertionType: assertType,
                    assertionName: assertName,
                    durationText: nil,
                    isSystemProcess: isSys
                )
                if isSys {
                    if !sysList.contains(where: { $0.pid == item.pid && $0.assertionType == item.assertionType }) {
                        sysList.append(item)
                    }
                } else {
                    if !userList.contains(where: { $0.pid == item.pid && $0.assertionType == item.assertionType }) {
                        userList.append(item)
                    }
                }
            }
        }

        userList.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        sysList.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        return ScanResult(userBlockers: userList, systemBlockers: sysList)
    }

    /// Deterministic parser for `pmset -g assertions` output (used for offline verification & fallback).
    static func parsePmsetAssertions(_ output: String, excludingPID: Int32 = -1) -> ScanResult {
        var userList: [SleepBlockerItem] = []
        var sysList: [SleepBlockerItem] = []

        // Example line:
        //    pid 4821(ToDesk): [0x0002c747000187aa] 02:14:05 PreventUserIdleSystemSleep named: "Remote session"
        for rawLine in output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("pid ") else { continue }
            guard let parenOpen = line.firstIndex(of: "("),
                  let parenClose = line.firstIndex(of: ")"),
                  parenOpen < parenClose else { continue }
            let pidStr = line[line.index(line.startIndex, offsetBy: 4)..<parenOpen]
            guard let pid = Int32(pidStr), pid != excludingPID else { continue }
            let procName = String(line[line.index(after: parenOpen)..<parenClose])

            guard let matchedType = blockingAssertionTypes.first(where: { line.contains(" \($0) ") || line.hasSuffix(" \($0)") }) else {
                continue
            }

            var durationText: String? = nil
            if let bracketClose = line.firstIndex(of: "]") {
                let afterBracket = line[line.index(after: bracketClose)...].trimmingCharacters(in: .whitespaces)
                if let firstToken = afterBracket.split(separator: " ").first, firstToken.contains(":") {
                    durationText = String(firstToken)
                }
            }

            var assertName = ""
            if let namedRange = line.range(of: "named: \"") {
                let tail = line[namedRange.upperBound...]
                if let quoteEnd = tail.firstIndex(of: "\"") {
                    assertName = String(tail[..<quoteEnd])
                }
            }

            let isSys = systemProcessNames.contains(procName) || pid < 100
            let item = SleepBlockerItem(
                pid: pid,
                processName: procName,
                displayName: procName,
                bundleIdentifier: nil,
                assertionType: matchedType,
                assertionName: assertName,
                durationText: durationText,
                isSystemProcess: isSys
            )
            if isSys {
                sysList.append(item)
            } else {
                userList.append(item)
            }
        }
        return ScanResult(userBlockers: userList, systemBlockers: sysList)
    }

    @MainActor
    private static func classifyAsSystem(
        pid: Int32,
        processName: String,
        bundleID: String?,
        app: NSRunningApplication?
    ) -> Bool {
        if pid < 100 || systemProcessNames.contains(processName) {
            return true
        }
        if let app, let url = app.bundleURL, url.path.hasPrefix("/System/Library/CoreServices/") {
            return true
        }
        if let bundleID, bundleID.hasPrefix("com.apple."), app == nil {
            return true
        }
        return false
    }
}
