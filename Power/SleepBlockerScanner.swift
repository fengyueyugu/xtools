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
        var succeeded = true
    }

    @MainActor
    static func scanCurrent(excludingPID: Int32 = ProcessInfo.processInfo.processIdentifier) -> ScanResult {
        var unmanaged: Unmanaged<CFDictionary>?
        let kr = IOPMCopyAssertionsByProcess(&unmanaged)
        guard kr == kIOReturnSuccess,
              let rawDict = unmanaged?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else {
            return ScanResult(userBlockers: [], systemBlockers: [], succeeded: false)
        }

        let runningApps = Dictionary(
            NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let currentUID = getuid()


        var userList: [SleepBlockerItem] = []
        var sysList: [SleepBlockerItem] = []

        for (pidNum, assertions) in rawDict.sorted(by: { $0.key.intValue < $1.key.intValue }) {
            let outerPID = pidNum.int32Value
            for entry in assertions {
                guard let assertType = entry[kIOPMAssertionTypeKey as String] as? String,
                      blockingAssertionTypes.contains(assertType),
                      (entry[kIOPMAssertionLevelKey as String] as? NSNumber)?.intValue != 0 else {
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
                let process = processIdentity(for: effectivePID)
                let app = runningApps[effectivePID]
                let appURL = execPath.flatMap { enclosingAppURL(for: $0) }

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
                    uid: process?.uid,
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
                    appBundleURL: appURL,
                    launchAgentLabel: nil,
                    launchAgentPlistPath: nil,
                    relatedPIDCount: 1,
                    assertionType: assertType,
                    assertionName: isProxied ? "经由系统代理 · \(assertName)" : assertName,
                    durationText: nil,
                    isSystemProcess: isSys, started: process?.started
                )
                if isSys {
                    if !sysList.contains(where: { $0.pid == item.pid && $0.assertionType == item.assertionType }) {
                        sysList.append(item)
                    }
                } else {
                    // Deduplicate by app bundle URL if multiple sub-processes of the same app hold assertions
                    let sameAppExists = item.appBundleURL != nil && userList.contains(where: { $0.appBundleURL == item.appBundleURL })
                    if !sameAppExists && !userList.contains(where: { $0.pid == item.pid }) {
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
                appBundleURL: nil,
                launchAgentLabel: nil,
                launchAgentPlistPath: nil,
                relatedPIDCount: 1,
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

    /// Parses `launchctl list` output into `[PID: Label]`.
    static func parseLaunchctlList(_ output: String) -> [Int32: String] {
        var map: [Int32: String] = [:]
        for rawLine in output.split(separator: "\n") {
            let parts = rawLine.split(whereSeparator: { $0.isWhitespace })
            guard parts.count >= 3, let pid = Int32(parts[0]), pid > 0 else { continue }
            map[pid] = String(parts[2])
        }
        return map
    }

    static func readUserLaunchdPIDMap() -> [Int32: String] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = ["list"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard let text = String(data: data, encoding: .utf8) else { return [:] }
            return parseLaunchctlList(text)
        } catch {
            return [:]
        }
    }

    static func matchesAgent(_ plist: [String: Any], label: String, executable: String? = nil) -> Bool {
        guard !label.isEmpty, !label.hasPrefix("application."), !label.hasPrefix("com.apple."),
              !label.contains("/"), plist["Label"] as? String == label,
              (plist["KeepAlive"] as? Bool == true || plist["KeepAlive"] is [String: Any]),
              let path = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first,
              path.hasPrefix("/") else { return false }
        guard let executable else { return true }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath() == URL(fileURLWithPath: executable).resolvingSymlinksInPath()
    }

    static func findUserLaunchAgentPlist(label: String, executable: String? = nil) -> String? {
        let fm = FileManager.default
        let directories = [fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents"),
                           URL(fileURLWithPath: "/Library/LaunchAgents")]
        guard !label.contains("/"), !label.hasPrefix("application."), !label.hasPrefix("com.apple.") else { return nil }
        for directory in directories {
            let direct = directory.appendingPathComponent(label + ".plist")
            let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in [direct] + files where file.pathExtension == "plist" {
                guard let data = try? Data(contentsOf: file),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      matchesAgent(plist, label: label, executable: executable) else { continue }
                return file.path
            }
        }
        return nil
    }

    static func userPIDs(inAppBundle appURL: URL, currentUID: uid_t = getuid()) -> [Int32] {
        guard appURL.isFileURL, appURL.pathExtension.lowercased() == "app" else { return [] }
        let prefix = appURL.standardizedFileURL.path + "/"
        // proc_listallpids takes buffer bytes but returns a count of PIDs.
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        let capacity = Int(estimate) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size))
        guard count > 0 else { return [] }
        return pids.prefix(Int(count)).filter { pid in
            guard pid >= 100, pid != getpid(), processIdentity(for: pid)?.uid == currentUID,
                  let path = processPath(for: pid) else { return false }
            return path.hasPrefix(prefix)
        }
    }

    static func withServiceDetails(_ items: [SleepBlockerItem]) -> [SleepBlockerItem] {
        guard !items.isEmpty else { return [] }
        let agents = readUserLaunchdPIDMap()
        return items.map { item in
            var copy = item
            let family = item.appBundleURL.map { userPIDs(inAppBundle: $0) } ?? []
            copy.relatedPIDCount = max(1, family.count)
            for pid in [item.pid] + family {
                guard let label = agents[pid], let path = processPath(for: pid),
                      let plist = findUserLaunchAgentPlist(label: label, executable: path) else { continue }
                copy.launchAgentLabel = label
                copy.launchAgentPlistPath = plist
                break
            }
            return copy
        }
    }

    static func processPath(for pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard len > 0 else { return nil }
        return String(cString: buffer)
    }

    static func processIdentity(for pid: Int32) -> (uid: uid_t, started: UInt64)? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let res = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard res == size else { return nil }
        return (info.pbi_uid, info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec)
    }

    /// Finds the outermost enclosing `.app` bundle URL if `execPath` belongs to an app or its embedded extension/helper.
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
                    return "\(appName)（\(leaf) 扩展）"
                }
                if leaf.caseInsensitiveCompare(appName) != .orderedSame {
                    return "\(appName)（\(leaf)）"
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
        if uid != currentUID || execPath == nil {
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
