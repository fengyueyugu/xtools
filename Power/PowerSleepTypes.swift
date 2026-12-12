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
    let sleepDisabled: Bool

    var powerDescription: String {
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

        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for item in list {
                guard let desc = IOPSGetPowerSourceDescription(blob, item)?.takeUnretainedValue() as? [String: Any] else { continue }
                let type = desc[kIOPSTypeKey as String] as? String
                if type == (kIOPSInternalBatteryType as String) {
                    hasBat = true
                    if let state = desc[kIOPSPowerSourceStateKey as String] as? String {
                        onAC = (state == (kIOPSACPowerValue as String))
                    }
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
            sleepDisabled: sleepDisabled
        )
    }

    static func readSleepDisabled() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard let text = String(data: data, encoding: .utf8) else { return false }
            return parseSleepDisabled(from: text)
        } catch {
            return false
        }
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

struct SleepBlockerItem: Identifiable, Equatable, Sendable {
    var id: String { "\(pid):\(assertionType):\(assertionName)" }
    let pid: Int32
    let processName: String
    let displayName: String
    let bundleIdentifier: String?
    let assertionType: String
    let assertionName: String
    let durationText: String?
    let isSystemProcess: Bool
    var needsForceQuit: Bool = false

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
