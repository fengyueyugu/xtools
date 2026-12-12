import AppKit
import Darwin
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
        "runningboardd",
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
        "dasd",
        "logd",
        "fseventsd",
        "cfprefsd",
        "notifyd",
        "opendirectoryd",
        "thermald",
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
        let currentUID = getuid()

        var userList: [SleepBlockerItem] = []
        var sysList: [SleepBlockerItem] = []

        for (pidNum, assertions) in rawDict {
            let outerPID = pidNum.int32Value
            for entry in assertions {
                guard let assertType = entry[kIOPMAssertionTypeKey as String] as? String,
                      blockingAssertionTypes.contains(assertType) else {
                    continue
                }

                // Resolve proxy assertions (e.g., runningboardd holding an assertion on behalf of an app extension).
                let behalfPID = (entry["AssertionOnBehalfOfPID"] as? NSNumber)?.int32Value
                let effectivePID: Int32
                let isProxied: Bool
                if let behalfPID, behalfPID > 0, behalfPID != outerPID {
                    effectivePID = behalfPID
                    isProxied = true
                } else {
                    effectivePID = outerPID
                    isProxied = false
                }

                if effectivePID == excludingPID { continue }

                let assertName = (entry[kIOPMAssertionNameKey as String] as? String) ?? ""
                let execPath = processPath(for: effectivePID)
                let procUID = processUID(for: effectivePID)
                let app = runningApps[effectivePID]

                let fallbackName = execPath.map { URL(fileURLWithPath: $0).lastPathComponent }
                    ?? (isProxied ? "PID \(effectivePID)" : ((entry["Process Name"] as? String) ?? "PID \(effectivePID)"))
                let procName = isProxied ? fallbackName : ((entry["Process Name"] as? String) ?? fallbackName)
                let bundleID = app?.bundleIdentifier
                let displayName = resolveDisplayName(
                    app: app,
                    execPath: execPath,
                    fallbackName: procName
                )

                let isSys = classifyAsSystem(
                    pid: effectivePID,
                    uid: procUID,
                    currentUID: currentUID,
                    processName: procName,
                    execPath: execPath,
                    bundleID: bundleID,
                    app: app
                )

                let item = SleepBlockerItem(
                    pid: effectivePID,
                    processName: procName,
                    displayName: displayName,
                    bundleIdentifier: bundleID,
                    assertionType: assertType,
                    assertionName: isProxied ? "经由系统代理 · \(assertName)" : assertName,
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

        let lines = output.split(separator: "\n", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }

        for i in lines.indices {
            let line = lines[i]
            guard line.hasPrefix("pid ") else { continue }
            guard let parenOpen = line.firstIndex(of: "("),
                  let parenClose = line.firstIndex(of: ")"),
                  parenOpen < parenClose else { continue }
            let pidStr = line[line.index(line.startIndex, offsetBy: 4)..<parenOpen]
            guard let outerPID = Int32(pidStr) else { continue }
            let outerName = String(line[line.index(after: parenOpen)..<parenClose])

            guard let matchedType = blockingAssertionTypes.first(where: { line.contains(" \($0) ") || line.hasSuffix(" \($0)") }) else {
                continue
            }

            // Look ahead one line for "Created for PID: <pid>."
            var effectivePID = outerPID
            var procName = outerName
            var proxied = false
            if i + 1 < lines.count, lines[i + 1].hasPrefix("Created for PID:") {
                let tail = lines[i + 1].dropFirst("Created for PID:".count)
                    .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
                if let target = Int32(tail), target > 0 {
                    effectivePID = target
                    proxied = true
                }
            }
            if effectivePID == excludingPID { continue }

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

            if proxied {
                if let extStart = assertName.range(of: "extension<"),
                   let extEnd = assertName[extStart.upperBound...].firstIndex(of: "[") {
                    procName = String(assertName[extStart.upperBound..<extEnd])
                } else {
                    procName = "PID \(effectivePID)"
                }
            }

            let isSys = (!proxied && systemProcessNames.contains(procName)) || effectivePID < 100
            let item = SleepBlockerItem(
                pid: effectivePID,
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

    static func processPath(for pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard len > 0 else { return nil }
        return String(cString: buffer)
    }

    static func processUID(for pid: Int32) -> uid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let res = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard res == size else { return nil }
        return info.pbi_uid
    }

    /// Finds the enclosing `.app` bundle URL if `execPath` belongs to an app or its embedded extension/helper.
    static func enclosingAppURL(for execPath: String) -> URL? {
        var url = URL(fileURLWithPath: execPath)
        var best: URL? = nil
        while url.path != "/" {
            if url.pathExtension.lowercased() == "app" {
                best = url
            }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        return best
    }

    @MainActor
    private static func resolveDisplayName(
        app: NSRunningApplication?,
        execPath: String?,
        fallbackName: String
    ) -> String {
        if let localized = app?.localizedName, !localized.isEmpty {
            return localized
        }
        if let execPath {
            let leaf = URL(fileURLWithPath: execPath).lastPathComponent
            if let appURL = enclosingAppURL(for: execPath) {
                let appName = appURL.deletingPathExtension().lastPathComponent
                if execPath.contains(".appex/") {
                    return "\(appName) · \(leaf) 扩展"
                }
                if leaf.caseInsensitiveCompare(appName) != .orderedSame {
                    return "\(appName) · \(leaf)"
                }
                return appName
            }
            return leaf
        }
        return fallbackName
    }

    @MainActor
    private static func classifyAsSystem(
        pid: Int32,
        uid: uid_t?,
        currentUID: uid_t,
        processName: String,
        execPath: String?,
        bundleID: String?,
        app: NSRunningApplication?
    ) -> Bool {
        // Processes owned by root or another user cannot be terminated by an unprivileged user app.
        if let uid, uid != currentUID {
            return true
        }
        if pid < 100 || systemProcessNames.contains(processName) {
            return true
        }
        if let execPath {
            if execPath.hasPrefix("/System/") || execPath.hasPrefix("/usr/libexec/") || execPath.hasPrefix("/usr/sbin/") || execPath.hasPrefix("/sbin/") {
                return true
            }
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
