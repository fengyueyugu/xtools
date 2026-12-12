import AppKit
import ApplicationServices
import CoreGraphics
import ObjectiveC.runtime

struct SpaceShortcut {
    let keyCode: CGKeyCode
    let flags: CGEventFlags
}

struct DisplaySpaceInfo: Identifiable, Equatable {
    let spaceID: Int
    let index: Int          // 0-based among desktop spaces on this display
    let isCurrent: Bool

    var id: Int { spaceID }
    var title: String { "桌面 \(index + 1)" }
}

struct SpaceTransitionResult {
    let succeeded: Bool
    let targetSpaceID: Int?
    let stepsFromPreviousSpace: Int
    let message: String?
}

@MainActor enum WindowGatherSpaceManager {
    private static let missionControlURL = URL(fileURLWithPath: "/System/Applications/Mission Control.app")

    private typealias MainConnFn = @convention(c) () -> Int32
    private typealias CopyManagedDisplaySpacesFn = @convention(c) (Int32) -> CFArray?
    private typealias WindowSpacesFn = @convention(c) (Int32, UInt64, CFArray) -> CFArray?

    private static let skyLightHandle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
        RTLD_LAZY
    )

    private static var mainConnectionID: Int32? {
        guard let handle = skyLightHandle,
              let sym = dlsym(handle, "SLSMainConnectionID") else { return nil }
        let fn = unsafeBitCast(sym, to: MainConnFn.self)
        return fn()
    }

    /// Read-only query of all desktop Spaces on a given display UUID (works with SIP enabled on macOS 14–27).
    static func listSpaces(for displayID: String) -> [DisplaySpaceInfo] {
        guard let conn = mainConnectionID,
              let handle = skyLightHandle,
              let sym = dlsym(handle, "SLSCopyManagedDisplaySpaces") else {
            return []
        }
        let copySpaces = unsafeBitCast(sym, to: CopyManagedDisplaySpacesFn.self)
        guard let rawDisplays = copySpaces(conn) as? [[String: Any]] else { return [] }

        let matched = rawDisplays.first {
            ($0["Display Identifier"] as? String)?.caseInsensitiveCompare(displayID) == .orderedSame
        } ?? (rawDisplays.count == 1 ? rawDisplays.first : nil)

        guard let displayDict = matched,
              let spaces = displayDict["Spaces"] as? [[String: Any]] else {
            return []
        }
        let currentID = (displayDict["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int

        var result: [DisplaySpaceInfo] = []
        var desktopIndex = 0
        for space in spaces {
            let type = space["type"] as? Int ?? 0
            guard type == 0, let sid = space["ManagedSpaceID"] as? Int else { continue }
            result.append(DisplaySpaceInfo(spaceID: sid, index: desktopIndex, isCurrent: sid == currentID))
            desktopIndex += 1
        }
        return result
    }

    static func currentSpaceID(for displayID: String) -> Int? {
        listSpaces(for: displayID).first(where: \.isCurrent)?.spaceID
    }

    static func spaces(for windowID: CGWindowID) -> Set<Int>? {
        guard let connection = mainConnectionID,
              let symbol = dlsym(skyLightHandle, "SLSCopySpacesForWindows") else { return nil }
        let read = unsafeBitCast(symbol, to: WindowSpacesFn.self)
        let windows = [NSNumber(value: windowID)] as CFArray
        guard let ids = read(connection, 7, windows) as? [NSNumber] else { return nil }
        return Set(ids.map(\.intValue))
    }

    /// Requests the native transfer. Callers verify the new Space before committing membership.
    static func requestMove(_ windows: [CGWindowID], to spaceID: Int) -> Bool {
        guard #available(macOS 26.4, *), !windows.isEmpty, spaceID > 0, AXIsProcessTrusted(),
              skyLightHandle != nil,
              let operationClass = NSClassFromString("SLSBridgedMoveWindowsToManagedSpaceOperation") else { return false }
        let initialize = NSSelectorFromString("initWithWindows:spaceID:")
        let perform = NSSelectorFromString("performWithWMBridgeDelegate")
        guard let initializer = class_getInstanceMethod(operationClass, initialize),
              let performer = class_getInstanceMethod(operationClass, perform),
              method_getNumberOfArguments(initializer) == 4, method_getNumberOfArguments(performer) == 2,
              let allocation = (operationClass as AnyObject).perform(NSSelectorFromString("alloc")) else { return false }
        typealias Initialize = @convention(c) (AnyObject, Selector, NSArray, UInt64) -> Unmanaged<AnyObject>?
        typealias Perform = @convention(c) (AnyObject, Selector) -> Void
        let make = unsafeBitCast(method_getImplementation(initializer), to: Initialize.self)
        let invoke = unsafeBitCast(method_getImplementation(performer), to: Perform.self)
        let windowNumbers = windows.map { NSNumber(value: $0) } as NSArray
        guard let operation = make(allocation.takeUnretainedValue(), initialize, windowNumbers, UInt64(spaceID))?.takeRetainedValue()
        else { return false }
        invoke(operation, perform)
        return true
    }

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

    /// Switches targetDisplay to an already-existing desktop Space by index (0-based).
    static func switchToExistingSpace(_ target: DisplaySpaceInfo, on targetDisplay: MenuBarDisplay) async -> SpaceTransitionResult {
        if currentSpaceID(for: targetDisplay.id) == target.spaceID {
            return SpaceTransitionResult(succeeded: true, targetSpaceID: target.spaceID, stepsFromPreviousSpace: 0, message: nil)
        }
        guard AXIsProcessTrusted() else {
            return SpaceTransitionResult(succeeded: false, targetSpaceID: nil, stepsFromPreviousSpace: 0, message: "需要「辅助功能」权限才能切换系统桌面。")
        }
        let hosts = missionControlHostElements()
        guard !hosts.isEmpty else {
            return SpaceTransitionResult(succeeded: false, targetSpaceID: nil, stepsFromPreviousSpace: 0, message: "未找到系统窗口管理器（WindowManager）进程。")
        }

        let beforeSpaces = listSpaces(for: targetDisplay.id)
        guard let target = beforeSpaces.first(where: { $0.spaceID == target.spaceID }) else {
            return SpaceTransitionResult(succeeded: false, targetSpaceID: nil, stepsFromPreviousSpace: 0, message: "选定的桌面已不存在。")
        }
        let prevIndex = beforeSpaces.firstIndex(where: \.isCurrent) ?? 0

        await openMissionControl()

        var snapshot = MissionControlSpacesSnapshot(spaceButtons: [], selectedIndex: nil, addButton: nil)
        for _ in 0..<8 {
            try? await Task.sleep(nanoseconds: 130_000_000)
            snapshot = inspectMissionControlSpaces(hosts: hosts, displayBounds: targetDisplay.bounds)
            if snapshot.spaceButtons.count > target.index {
                break
            }
        }

        guard snapshot.spaceButtons.indices.contains(target.index) else {
            await postKeyCombo(keyCode: 53, flags: [])
            try? await Task.sleep(nanoseconds: 250_000_000)
            return SpaceTransitionResult(succeeded: false, targetSpaceID: nil, stepsFromPreviousSpace: 0, message: "未能在调度中心定位「\(target.title)」。")
        }

        _ = AXUIElementPerformAction(snapshot.spaceButtons[target.index], kAXPressAction as CFString)

        // Wait until SkyLight confirms the display actually switched to target.spaceID.
        var switched = false
        for _ in 0..<12 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if currentSpaceID(for: targetDisplay.id) == target.spaceID {
                switched = true
                break
            }
        }
        try? await Task.sleep(nanoseconds: 250_000_000)

        return SpaceTransitionResult(
            succeeded: switched,
            targetSpaceID: switched ? target.spaceID : currentSpaceID(for: targetDisplay.id),
            stepsFromPreviousSpace: abs(target.index - prevIndex),
            message: switched ? nil : "未能切换到「\(target.title)」。"
        )
    }

    /// Creates a brand-new blank desktop Space on targetDisplay and switches targetDisplay to it.
    static func createAndSwitchToNewBlankSpace(on targetDisplay: MenuBarDisplay) async -> SpaceTransitionResult {
        guard AXIsProcessTrusted() else {
            return SpaceTransitionResult(succeeded: false, targetSpaceID: nil, stepsFromPreviousSpace: 0, message: "需要「辅助功能」权限才能创建新的系统桌面。")
        }
        let hosts = missionControlHostElements()
        guard !hosts.isEmpty else {
            return SpaceTransitionResult(succeeded: false, targetSpaceID: nil, stepsFromPreviousSpace: 0, message: "未找到系统窗口管理器（WindowManager）进程。")
        }

        let beforeSpaces = listSpaces(for: targetDisplay.id)
        let beforeIDs = Set(beforeSpaces.map(\.spaceID))
        let prevIndex = beforeSpaces.firstIndex(where: \.isCurrent) ?? max(0, beforeSpaces.count - 1)

        await openMissionControl()

        var snapshot = MissionControlSpacesSnapshot(spaceButtons: [], selectedIndex: nil, addButton: nil)
        for _ in 0..<8 {
            try? await Task.sleep(nanoseconds: 140_000_000)
            snapshot = inspectMissionControlSpaces(hosts: hosts, displayBounds: targetDisplay.bounds)
            if snapshot.addButton != nil {
                break
            }
        }

        guard let addButton = snapshot.addButton else {
            await postKeyCombo(keyCode: 53, flags: [])
            try? await Task.sleep(nanoseconds: 250_000_000)
            return SpaceTransitionResult(succeeded: false, targetSpaceID: nil, stepsFromPreviousSpace: 0, message: "未能在调度中心定位「+ 新建桌面」按钮。")
        }

        let beforeButtonCount = snapshot.spaceButtons.count
        _ = AXUIElementPerformAction(addButton, kAXPressAction as CFString)

        var afterSnapshot = snapshot
        for _ in 0..<12 {
            try? await Task.sleep(nanoseconds: 120_000_000)
            afterSnapshot = inspectMissionControlSpaces(hosts: hosts, displayBounds: targetDisplay.bounds)
            if afterSnapshot.spaceButtons.count > beforeButtonCount {
                break
            }
        }

        let afterSpaces = listSpaces(for: targetDisplay.id)
        let newSpace = afterSpaces.first { !beforeIDs.contains($0.spaceID) }
        let created = newSpace != nil

        if created, let newestButton = afterSnapshot.spaceButtons.last {
            _ = AXUIElementPerformAction(newestButton, kAXPressAction as CFString)
        } else {
            await postKeyCombo(keyCode: 53, flags: [])
        }

        // Wait until SkyLight confirms the display actually landed on the new Space.
        var landedID: Int?
        if let expectedID = newSpace?.spaceID {
            for _ in 0..<14 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if currentSpaceID(for: targetDisplay.id) == expectedID {
                    landedID = expectedID
                    break
                }
            }
        }
        try? await Task.sleep(nanoseconds: 280_000_000)

        let finalSpaces = listSpaces(for: targetDisplay.id)
        let finalIndex = finalSpaces.firstIndex(where: { $0.spaceID == landedID }) ?? max(0, finalSpaces.count - 1)
        let steps = max(1, finalIndex - prevIndex)

        return SpaceTransitionResult(
            succeeded: created && landedID != nil,
            targetSpaceID: landedID ?? currentSpaceID(for: targetDisplay.id),
            stepsFromPreviousSpace: steps,
            message: (created && landedID != nil) ? nil : "新桌面已创建但未能自动切换过去。"
        )
    }

    private static func openMissionControl() async {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        do {
            _ = try await NSWorkspace.shared.openApplication(at: missionControlURL, configuration: config)
        } catch {
            await postKeyCombo(keyCode: 126, flags: .maskControl)
        }
    }

    // MARK: - Mission Control AX Inspection (macOS 15–27 WindowManager)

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

    private static func postKeyCombo(keyCode: CGKeyCode, flags: CGEventFlags) async {
        let source = CGEventSource(stateID: .combinedSessionState)
        guard !Task.isCancelled,
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else { return }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        defer { up.post(tap: .cghidEventTap) }
        try? await Task.sleep(for: .milliseconds(45))
    }
}
