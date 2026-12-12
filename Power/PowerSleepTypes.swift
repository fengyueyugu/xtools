import Foundation
import IOKit.ps

enum PowerMode: String, CaseIterable, Codable, Sendable {
    case travelSleep
    case serverAwake

    var title: String {
        switch self {
        case .travelSleep: "出行休眠"
        case .serverAwake: "服务器常驻"
        }
    }
}

enum PowerWakeMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case tripleEscape
    case anyLocalKey

    var id: Self { self }

    var label: String {
        switch self {
        case .tripleEscape: "连按 3 次 Esc"
        case .anyLocalKey: "任意本地按键"
        }
    }
}

struct PowerSourceSnapshot: Equatable, Sendable {
    let isOnACPower: Bool
    let batteryPercent: Int?
    let hasBattery: Bool
    let sleepDisabled: Bool?
    var sourceKnown = true

    var powerDescription: String {
        if !sourceKnown { return "暂时无法读取供电信息" }
        if !hasBattery { return "电源适配器" }
        let source = isOnACPower ? "电源适配器" : "电池供电"
        if let pct = batteryPercent {
            return "\(source) · \(pct)%"
        }
        return source
    }

    static func current() -> PowerSourceSnapshot {
        var onAC = true
        var batteryPct: Int? = nil
        var hasBat = false
        var known = false

        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            known = true
            for item in list {
                guard let desc = IOPSGetPowerSourceDescription(blob, item)?.takeUnretainedValue() as? [String: Any] else { known = false; continue }
                let type = desc[kIOPSTypeKey as String] as? String
                if type == (kIOPSInternalBatteryType as String) {
                    hasBat = true
                    if let state = desc[kIOPSPowerSourceStateKey as String] as? String {
                        onAC = (state == (kIOPSACPowerValue as String))
                        if !onAC && state != (kIOPSBatteryPowerValue as String) { known = false }
                    } else { known = false }
                    if let current = desc[kIOPSCurrentCapacityKey as String] as? Int,
                       let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int,
                       maxCap > 0 {
                        batteryPct = Int((Double(current) / Double(maxCap) * 100.0).rounded())
                    }
                }
            }
        }

        let sleepDisabled = readSleepDisabled()
        return PowerSourceSnapshot(
            isOnACPower: onAC,
            batteryPercent: batteryPct,
            hasBattery: hasBat,
            sleepDisabled: sleepDisabled, sourceKnown: known
        )
    }

    // Read the same root-domain property directly. A missing property is
    // unknown, never evidence that sleep is enabled.
    static func readSleepDisabled() -> Bool? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "SleepDisabled" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool
    }

    static func parseSleepDisabled(from pmsetOutput: String) -> Bool {
        for rawLine in pmsetOutput.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("SleepDisabled") {
                let parts = line.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 2, parts[1] == "1" {
                    return true
                }
            }
        }
        return false
    }
}

struct SuspendedLaunchAgent: Identifiable, Equatable, Sendable, Codable {
    var id: String { label }
    let label: String
    let plistPath: String?
    let appDisplayName: String
}

struct SleepBlockerItem: Identifiable, Equatable, Sendable {
    var id: String { "\(pid):\(assertionType):\(assertionName)" }
    let pid: Int32
    let processName: String
    let displayName: String
    let bundleIdentifier: String?
    let appBundleURL: URL?
    var launchAgentLabel: String?
    var launchAgentPlistPath: String?
    var relatedPIDCount: Int
    let assertionType: String
    let assertionName: String
    let durationText: String?
    let isSystemProcess: Bool
    var forceMembers: [Int32: UInt64] = [:]
    var needsForceQuit: Bool { !forceMembers.isEmpty }
    var started: UInt64?

    func matchesProcess(_ other: SleepBlockerItem) -> Bool {
        !isSystemProcess && !other.isSystemProcess && pid > 1 && pid == other.pid &&
            started != nil && started == other.started && processName == other.processName &&
            bundleIdentifier == other.bundleIdentifier && appBundleURL == other.appBundleURL
    }

    var friendlyReason: String {
        switch assertionType {
        case "PreventUserIdleSystemSleep", "NoIdleSleepAssertion":
            return "阻止系统空闲休眠"
        case "PreventSystemSleep":
            return "强制阻止系统休眠"
        case "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion":
            return "阻止显示器休眠"
        default:
            return assertionType
        }
    }
}
