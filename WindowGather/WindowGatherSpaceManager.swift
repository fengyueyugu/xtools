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
        // Top-center y = minY + 12 is inside the collapsed Spaces strip while staying far away from Hot Corners.
        let expandStripPoint = CGPoint(x: bounds.midX, y: bounds.minY + 12)
        let safeCenter = CGPoint(x: bounds.midX, y: bounds.midY)

        // Open Mission Control cleanly without touching any screen corner (avoids triggering Hot Corners).
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        do {
            _ = try await NSWorkspace.shared.openApplication(at: missionControlURL, configuration: config)
        } catch {
            postKeyCombo(keyCode: 126, flags: .maskControl)
        }

        try? await Task.sleep(nanoseconds: 450_000_000)

        // Move pointer into the top-CENTER collapsed Spaces bar to expand it on targetDisplay.
        CGWarpMouseCursorPosition(expandStripPoint)
        postMouseMove(to: expandStripPoint)
        try? await Task.sleep(nanoseconds: 280_000_000)

        var snapshot = inspectMissionControlSpaces(hosts: missionControlHosts, displayBounds: bounds)

        if snapshot.addButton == nil {
            // Retry once with pointer nudged gently rightward along the top strip (still far from right corner).
            let retryPoint = CGPoint(x: bounds.midX + min(180, bounds.width * 0.2), y: bounds.minY + 16)
            CGWarpMouseCursorPosition(retryPoint)
            postMouseMove(to: retryPoint)
            try? await Task.sleep(nanoseconds: 300_000_000)
            snapshot = inspectMissionControlSpaces(hosts: missionControlHosts, displayBounds: bounds)
        }

        let addButton = snapshot.addButton ?? probeAddDesktopButtonByPosition(displayBounds: bounds)

        guard let addButton else {
            postKeyCombo(keyCode: 53, flags: []) // Exit Mission Control cleanly
            CGWarpMouseCursorPosition(safeCenter)
            try? await Task.sleep(nanoseconds: 280_000_000)
            return SpaceCreationResult(
                created: false,
                stepsFromPreviousSpace: 0,
                message: "系统调度中心未向辅助功能暴露「+ 新建桌面」按钮，已在当前桌面为您完成汇聚并开启顶部悬浮切换条。"
            )
        }

        let beforeCount = snapshot.spaceButtons.count
        let previousIndex = snapshot.selectedIndex ?? max(0, beforeCount - 1)

        // Trigger '+' strictly via AXPress (only click verified frame if AXPress fails).
        let pressStatus = AXUIElementPerformAction(addButton, kAXPressAction as CFString)
        if pressStatus != .success, let rect = WindowGatherAX.frame(of: addButton),
           rect.midX < bounds.maxX - 6, rect.midY > bounds.minY + 4 {
            postClick(at: CGPoint(x: rect.midX, y: rect.midY))
        }

        // Wait until the new Space appears in the Spaces bar.
        var afterSnapshot = snapshot
        for _ in 0..<10 {
            try? await Task.sleep(nanoseconds: 140_000_000)
            afterSnapshot = inspectMissionControlSpaces(hosts: missionControlHosts, displayBounds: bounds)
            if afterSnapshot.spaceButtons.count > beforeCount {
                break
            }
        }

        let created = afterSnapshot.spaceButtons.count > beforeCount || pressStatus == .success
        let newCount = afterSnapshot.spaceButtons.count
        let targetSpaceIndex = max(0, newCount - 1)
        let stepsFromPrevious = max(1, targetSpaceIndex - previousIndex)

        // Switch directly to the newly created rightmost blank Space (also exits Mission Control).
        if let newestSpace = afterSnapshot.spaceButtons.last {
            let switchStatus = AXUIElementPerformAction(newestSpace, kAXPressAction as CFString)
            if switchStatus != .success, let rect = WindowGatherAX.frame(of: newestSpace) {
                postClick(at: CGPoint(x: rect.midX, y: rect.midY))
            }
        } else {
            postKeyCombo(keyCode: 53, flags: [])
        }

        CGWarpMouseCursorPosition(safeCenter)
        try? await Task.sleep(nanoseconds: 520_000_000)

        return SpaceCreationResult(
            created: created,
            stepsFromPreviousSpace: stepsFromPrevious,
            message: created ? nil : "未能确认新桌面创建成功，已在当前桌面为您完成汇聚并开启顶部悬浮切换条。"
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

    private static func probeAddDesktopButtonByPosition(displayBounds: CGRect) -> AXUIElement? {
        let systemWide = AXUIElementCreateSystemWide()
        let xOffsets: [CGFloat] = [28, 44, 64, 88]
        let yOffsets: [CGFloat] = [28, 48, 68, 92]
        for yOff in yOffsets {
            for xOff in xOffsets {
                let x = Float(displayBounds.maxX - xOff)
                let y = Float(displayBounds.minY + yOff)
                var hit: AXUIElement?
                guard AXUIElementCopyElementAtPosition(systemWide, x, y, &hit) == .success,
                      let element = hit else { continue }
                if isAddDesktopElement(element) {
                    return element
                }
            }
        }
        return nil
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
        var allButtons: [(element: AXUIElement, frame: CGRect, identifier: String, description: String, title: String, selected: Bool)] = []
        for host in hosts {
            collectTopStripButtons(element: host, displayBounds: displayBounds, depth: 0, into: &allButtons)
        }

        var addButton: AXUIElement?
        var spaceButtons: [(element: AXUIElement, frame: CGRect, selected: Bool)] = []

        for item in allButtons {
            let lowerID = item.identifier.lowercased()
            let lowerDesc = item.description.lowercased()
            let lowerTitle = item.title.lowercased()

            let isAdd = lowerID.contains("add")
                || lowerDesc.contains("add desktop")
                || lowerDesc.contains("添加桌面")
                || lowerDesc.contains("新建桌面")
                || lowerTitle == "+"
                || lowerDesc == "+"
            if isAdd {
                addButton = item.element
                continue
            }

            let isSpace = lowerID.contains("space")
                || lowerDesc.contains("desktop")
                || lowerDesc.contains("桌面")
                || lowerTitle.contains("desktop")
                || lowerTitle.contains("桌面")
            if isSpace {
                spaceButtons.append((item.element, item.frame, item.selected))
            }
        }

        spaceButtons.sort { $0.frame.minX < $1.frame.minX }

        // Fallback: if "+" wasn't matched by localized label, look for a compact button to the right of the spaces strip.
        if addButton == nil, let rightmostSpace = spaceButtons.last {
            addButton = allButtons.first { candidate in
                candidate.frame.minX >= rightmostSpace.frame.maxX - 8
                    && candidate.frame.width <= 90
                    && candidate.frame.height <= 90
            }?.element
        }

        let selectedIndex = spaceButtons.firstIndex(where: \.selected)
        return MissionControlSpacesSnapshot(
            spaceButtons: spaceButtons.map(\.element),
            selectedIndex: selectedIndex,
            addButton: addButton
        )
    }

    private static func collectTopStripButtons(
        element: AXUIElement,
        displayBounds: CGRect,
        depth: Int,
        into results: inout [(element: AXUIElement, frame: CGRect, identifier: String, description: String, title: String, selected: Bool)]
    ) {
        if depth > 14 { return }
        var roleRaw: CFTypeRef?
        let role = (AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRaw) == .success)
            ? (roleRaw as? String ?? "")
            : ""
        let subrole = stringAttr(element, kAXSubroleAttribute as String)

        if (role == kAXButtonRole as String || subrole.lowercased().contains("adddesktop")),
           let frame = WindowGatherAX.frame(of: element) {
            let center = CGPoint(x: frame.midX, y: frame.midY)
            // Mission Control's Spaces bar sits within the top ~240pt of the target display.
            if center.x >= displayBounds.minX && center.x <= displayBounds.maxX
                && center.y >= displayBounds.minY - 10 && center.y <= displayBounds.minY + 240 {
                let identifier = stringAttr(element, "AXIdentifier") + " " + subrole
                let description = stringAttr(element, kAXDescriptionAttribute as String)
                let title = stringAttr(element, kAXTitleAttribute as String)
                var selectedRaw: CFTypeRef?
                let selected = (AXUIElementCopyAttributeValue(element, kAXSelectedAttribute as CFString, &selectedRaw) == .success)
                    ? ((selectedRaw as? Bool) ?? false)
                    : false
                results.append((element, frame, identifier, description, title, selected))
            }
        }

        var childrenRaw: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRaw) == .success,
           let children = childrenRaw as? [AXUIElement], !children.isEmpty {
            for child in children {
                collectTopStripButtons(element: child, displayBounds: displayBounds, depth: depth + 1, into: &results)
            }
            return
        }
        var visibleRaw: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXVisibleChildrenAttribute as CFString, &visibleRaw) == .success,
           let visibleChildren = visibleRaw as? [AXUIElement] {
            for child in visibleChildren {
                collectTopStripButtons(element: child, displayBounds: displayBounds, depth: depth + 1, into: &results)
            }
        }
    }

    private static func stringAttr(_ element: AXUIElement, _ name: String) -> String {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &raw) == .success,
              let value = raw as? String else { return "" }
        return value
    }

    // MARK: - CGEvent Helpers

    private static func postMouseMove(to point: CGPoint) {
        let source = CGEventSource(stateID: .combinedSessionState)
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }

    private static func postMouseEvent(_ type: CGEventType, at point: CGPoint) {
        let source = CGEventSource(stateID: .combinedSessionState)
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }

    private static func postClick(at point: CGPoint) {
        CGWarpMouseCursorPosition(point)
        postMouseEvent(.leftMouseDown, at: point)
        usleep(60_000)
        postMouseEvent(.leftMouseUp, at: point)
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
