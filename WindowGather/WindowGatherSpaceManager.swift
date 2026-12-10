import AppKit
import ApplicationServices
import CoreGraphics

struct SpaceShortcut {
    let keyCode: CGKeyCode
    let flags: CGEventFlags
}

struct SpaceCreationResult {
    let created: Bool
    let stepsFromPreviousSpace: Int
    let message: String?
}

@MainActor enum WindowGatherSpaceManager {
    private static let missionControlURL = URL(fileURLWithPath: "/System/Applications/Mission Control.app")

    static func readSpaceSwitchShortcut(right: Bool) -> SpaceShortcut {
        let keyID = right ? "81" : "79"
        let fallbackKey: CGKeyCode = right ? 124 : 123
        let fallback = SpaceShortcut(keyCode: fallbackKey, flags: .maskControl)

        guard let domain = UserDefaults(suiteName: "com.apple.symbolichotkeys"),
              let hotkeys = domain.dictionary(forKey: "AppleSymbolicHotKeys"),
              let entry = hotkeys[keyID] as? [String: Any],
              let enabled = entry["enabled"] as? Bool, enabled,
              let value = entry["value"] as? [String: Any],
              let params = value["parameters"] as? [Int], params.count >= 3 else {
            return fallback
        }

        let keyCode = CGKeyCode(params[1])
        let rawFlags = UInt64(params[2])
        var flags: CGEventFlags = []
        if (rawFlags & UInt64(NSEvent.ModifierFlags.control.rawValue)) != 0 { flags.insert(.maskControl) }
        if (rawFlags & UInt64(NSEvent.ModifierFlags.option.rawValue)) != 0 { flags.insert(.maskAlternate) }
        if (rawFlags & UInt64(NSEvent.ModifierFlags.command.rawValue)) != 0 { flags.insert(.maskCommand) }
        if (rawFlags & UInt64(NSEvent.ModifierFlags.shift.rawValue)) != 0 { flags.insert(.maskShift) }
        if flags.isEmpty { flags = .maskControl }
        return SpaceShortcut(keyCode: keyCode, flags: flags)
    }

    static func createAndSwitchToNewBlankSpace(on targetDisplay: MenuBarDisplay) async -> SpaceCreationResult {
        guard AXIsProcessTrusted() else {
            return SpaceCreationResult(created: false, stepsFromPreviousSpace: 0, message: "需要「辅助功能」权限才能创建新的系统桌面。")
        }
        let missionControlHosts = missionControlHostElements()
        guard !missionControlHosts.isEmpty else {
            return SpaceCreationResult(created: false, stepsFromPreviousSpace: 0, message: "未找到系统窗口管理器（WindowManager / Dock）进程。")
        }

        let bounds = targetDisplay.bounds

        // Open Mission Control cleanly without touching any screen corner (avoids triggering Hot Corners).
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        do {
            _ = try await NSWorkspace.shared.openApplication(at: missionControlURL, configuration: config)
        } catch {
            postKeyCombo(keyCode: 126, flags: .maskControl)
        }

        // Poll up to ~1s for WindowManager's mc.display -> mc.spaces -> mc.spaces.add tree to populate.
        var snapshot = MissionControlSpacesSnapshot(spaceButtons: [], selectedIndex: nil, addButton: nil)
        for _ in 0..<8 {
            try? await Task.sleep(nanoseconds: 140_000_000)
            snapshot = inspectMissionControlSpaces(hosts: missionControlHosts, displayBounds: bounds)
            if snapshot.addButton != nil {
                break
            }
        }

        guard let addButton = snapshot.addButton else {
            postKeyCombo(keyCode: 53, flags: []) // Exit Mission Control cleanly
            try? await Task.sleep(nanoseconds: 250_000_000)
            return SpaceCreationResult(
                created: false,
                stepsFromPreviousSpace: 0,
                message: "系统调度中心未向辅助功能暴露「+ 新建桌面」按钮，已在当前桌面为您完成汇聚并开启顶部悬浮切换条。"
            )
        }

        let beforeCount = snapshot.spaceButtons.count
        let previousIndex = snapshot.selectedIndex ?? max(0, beforeCount - 1)

        // Trigger mc.spaces.add strictly via AXPress (zero mouse warping, zero corner clicks).
        let pressStatus = AXUIElementPerformAction(addButton, kAXPressAction as CFString)

        // Wait until the new Space appears in mc.spaces.list.
        var afterSnapshot = snapshot
        for _ in 0..<12 {
            try? await Task.sleep(nanoseconds: 130_000_000)
            afterSnapshot = inspectMissionControlSpaces(hosts: missionControlHosts, displayBounds: bounds)
            if afterSnapshot.spaceButtons.count > beforeCount {
                break
            }
        }

        let created = afterSnapshot.spaceButtons.count > beforeCount
        let newCount = afterSnapshot.spaceButtons.count
        let targetSpaceIndex = max(0, newCount - 1)
        let stepsFromPrevious = max(1, targetSpaceIndex - previousIndex)

        // Switch directly to the newly created rightmost blank Space (also exits Mission Control).
        if created, let newestSpace = afterSnapshot.spaceButtons.last {
            _ = AXUIElementPerformAction(newestSpace, kAXPressAction as CFString)
        } else {
            postKeyCombo(keyCode: 53, flags: [])
        }

        try? await Task.sleep(nanoseconds: 550_000_000)

        return SpaceCreationResult(
            created: created,
            stepsFromPreviousSpace: stepsFromPrevious,
            message: created ? nil : (pressStatus == .success ? "新桌面未在预期时间内出现，已在当前桌面为您完成汇聚。" : "无法触发新建桌面动作，已在当前桌面为您完成汇聚。")
        )
    }

    /// Moves windows that resided on the target display's previous Space into the newly created Space
    /// by holding the window titlebar and invoking macOS's native Space-switch shortcut (SIP-safe).
    static func bringWindowsFromPreviousSpace(
        apps: [(pid: pid_t, preferredTitle: String)],
        stepsRight: Int,
        targetDisplay: MenuBarDisplay
    ) async {
        guard !apps.isEmpty, stepsRight > 0, AXIsProcessTrusted() else { return }
        let leftShortcut = readSpaceSwitchShortcut(right: false)
        let rightShortcut = readSpaceSwitchShortcut(right: true)
        let bounds = targetDisplay.bounds
        let focusPoint = CGPoint(x: bounds.midX, y: bounds.midY)

        for app in apps {
            guard let running = NSRunningApplication(processIdentifier: app.pid), !running.isTerminated else { continue }

            // Return to the previous Space on targetDisplay.
            CGWarpMouseCursorPosition(focusPoint)
            for _ in 0..<stepsRight {
                postKeyCombo(keyCode: leftShortcut.keyCode, flags: leftShortcut.flags)
                try? await Task.sleep(nanoseconds: 420_000_000)
            }

            if running.isHidden { running.unhide() }
            WindowGatherAX.bringApplicationToFront(pid: app.pid)
            running.activate()
            try? await Task.sleep(nanoseconds: 140_000_000)

            guard let axWindow = WindowGatherAX.primaryWindow(for: app.pid, preferredTitle: app.preferredTitle),
                  let winFrame = WindowGatherAX.frame(of: axWindow) else {
                // Step back to new Space before continuing.
                for _ in 0..<stepsRight {
                    postKeyCombo(keyCode: rightShortcut.keyCode, flags: rightShortcut.flags)
                    try? await Task.sleep(nanoseconds: 420_000_000)
                }
                continue
            }

            if WindowGatherAX.isMinimized(axWindow) {
                AXUIElementSetAttributeValue(axWindow, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
            if WindowGatherAX.isFullscreen(axWindow) {
                AXUIElementSetAttributeValue(axWindow, "AXFullScreen" as CFString, kCFBooleanFalse)
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            WindowGatherAX.raise(axWindow)
            try? await Task.sleep(nanoseconds: 100_000_000)

            let currentFrame = WindowGatherAX.frame(of: axWindow) ?? winFrame
            // Pick a safe point on the titlebar strictly below the menu bar and away from traffic lights.
            let grabX = min(currentFrame.maxX - 36, currentFrame.minX + max(110, currentFrame.width * 0.45))
            let minSafeY = bounds.minY + targetDisplay.barHeight + 12
            let grabY = max(minSafeY, currentFrame.minY + 14)
            let grabPoint = CGPoint(x: grabX, y: grabY)

            CGWarpMouseCursorPosition(grabPoint)
            postMouseEvent(.leftMouseDown, at: grabPoint)
            try? await Task.sleep(nanoseconds: 140_000_000)

            for _ in 0..<stepsRight {
                postKeyCombo(keyCode: rightShortcut.keyCode, flags: rightShortcut.flags)
                try? await Task.sleep(nanoseconds: 460_000_000)
            }

            postMouseEvent(.leftMouseUp, at: grabPoint)
            try? await Task.sleep(nanoseconds: 160_000_000)
        }
    }

    // MARK: - Mission Control AX Inspection

    private struct MissionControlSpacesSnapshot {
        let spaceButtons: [AXUIElement]
        let selectedIndex: Int?
        let addButton: AXUIElement?
    }

    private static func missionControlHostElements() -> [AXUIElement] {
        let targetBundleIDs = ["com.apple.WindowManager", "com.apple.dock", "com.apple.dock.helper"]
        var pids: [pid_t] = []
        for app in NSWorkspace.shared.runningApplications {
            if let bid = app.bundleIdentifier, targetBundleIDs.contains(bid) {
                pids.append(app.processIdentifier)
            }
        }
        return pids.map { AXUIElementCreateApplication($0) }
    }

    private static func isAddDesktopElement(_ element: AXUIElement) -> Bool {
        let identifier = (stringAttr(element, "AXIdentifier") + " " + stringAttr(element, kAXSubroleAttribute as String)).lowercased()
        let description = stringAttr(element, kAXDescriptionAttribute as String).lowercased()
        let title = stringAttr(element, kAXTitleAttribute as String).lowercased()
        return identifier.contains("add")
            || description.contains("add desktop")
            || description.contains("添加桌面")
            || description.contains("新建桌面")
            || title == "+"
            || description == "+"
    }

    private static func inspectMissionControlSpaces(hosts: [AXUIElement], displayBounds: CGRect) -> MissionControlSpacesSnapshot {
        // Primary path (macOS 15–27 WindowManager): match mc.display by exact display bounds, then read mc.spaces directly.
        for host in hosts {
            if let displayGroup = findMissionControlDisplayGroup(in: host, matching: displayBounds),
               let spacesGroup = firstChild(of: displayGroup, identifier: "mc.spaces") {
                let addButton = firstChild(of: spacesGroup, identifier: "mc.spaces.add")
                    ?? children(of: spacesGroup).first(where: isAddDesktopElement)
                let listGroup = firstChild(of: spacesGroup, identifier: "mc.spaces.list")
                let rawButtons = listGroup.map(children(of:)) ?? []
                let spaceButtons = rawButtons.filter {
                    stringAttr($0, kAXRoleAttribute as String) == (kAXButtonRole as String)
                }
                let selectedIndex = spaceButtons.firstIndex { element in
                    var selectedRaw: CFTypeRef?
                    return AXUIElementCopyAttributeValue(element, kAXSelectedAttribute as CFString, &selectedRaw) == .success
                        && ((selectedRaw as? Bool) == true)
                }
                if addButton != nil || !spaceButtons.isEmpty {
                    return MissionControlSpacesSnapshot(
                        spaceButtons: spaceButtons,
                        selectedIndex: selectedIndex,
                        addButton: addButton
                    )
                }
            }
        }
        return MissionControlSpacesSnapshot(spaceButtons: [], selectedIndex: nil, addButton: nil)
    }

    private static func findMissionControlDisplayGroup(in root: AXUIElement, matching displayBounds: CGRect) -> AXUIElement? {
        var displayGroups: [(element: AXUIElement, frame: CGRect)] = []
        collectDisplayGroups(element: root, depth: 0, into: &displayGroups)
        guard !displayGroups.isEmpty else { return nil }
        // Exact / closest bounds match (handles multi-monitor layouts reliably).
        if let exact = displayGroups.first(where: {
            abs($0.frame.minX - displayBounds.minX) <= 4
                && abs($0.frame.minY - displayBounds.minY) <= 4
                && abs($0.frame.width - displayBounds.width) <= 4
                && abs($0.frame.height - displayBounds.height) <= 4
        }) {
            return exact.element
        }
        let targetCenter = CGPoint(x: displayBounds.midX, y: displayBounds.midY)
        return displayGroups.min { a, b in
            hypot(a.frame.midX - targetCenter.x, a.frame.midY - targetCenter.y)
                < hypot(b.frame.midX - targetCenter.x, b.frame.midY - targetCenter.y)
        }?.element
    }

    private static func collectDisplayGroups(
        element: AXUIElement,
        depth: Int,
        into results: inout [(element: AXUIElement, frame: CGRect)]
    ) {
        if depth > 4 { return }
        if stringAttr(element, "AXIdentifier") == "mc.display",
           let frame = WindowGatherAX.frame(of: element) {
            results.append((element, frame))
            return
        }
        for child in children(of: element) {
            collectDisplayGroups(element: child, depth: depth + 1, into: &results)
        }
    }

    private static func firstChild(of element: AXUIElement, identifier: String) -> AXUIElement? {
        children(of: element).first { stringAttr($0, "AXIdentifier") == identifier }
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        var raw: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &raw) == .success,
           let list = raw as? [AXUIElement] {
            return list
        }
        return []
    }

    private static func stringAttr(_ element: AXUIElement, _ name: String) -> String {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &raw) == .success,
              let value = raw as? String else { return "" }
        return value
    }

    // MARK: - CGEvent Helpers

    private static func postMouseEvent(_ type: CGEventType, at point: CGPoint) {
        let source = CGEventSource(stateID: .combinedSessionState)
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }

    private static func postKeyCombo(keyCode: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
        down?.flags = flags
        down?.post(tap: .cghidEventTap)
        usleep(45_000)
        let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        up?.flags = flags
        up?.post(tap: .cghidEventTap)
    }
}
