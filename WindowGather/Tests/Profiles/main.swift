import Foundation

func display(_ id: String, _ name: String, width: CGFloat = 1920) -> MenuBarDisplay {
    let rect = CGRect(x: 0, y: 0, width: width, height: 1080)
    return MenuBarDisplay(id: id, name: name, frame: rect, visibleFrame: rect, bounds: rect,
                          barHeight: 24, rightOfNotch: nil)
}

func group(_ number: Int, _ screen: MenuBarDisplay) -> PortableWindowGroup {
    PortableWindowGroup(number: number, displayName: screen.name, desktopIndex: 1,
        layout: .init(mode: .tiled, preset: .columns, columns: [0.45], row: 0.5),
        apps: [.init(bundleID: "com.example.Editor", executableName: nil, name: "Editor", regionIndex: 1,
                     windowFrame: .init(x: 0.45, y: 0, width: 0.55, height: 1))], activeIndex: 0)
}

try MainActor.assumeIsolated {
    let suite = "test.xtools.windowGroups." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = WindowGroupProfiles(defaults: defaults)
    let laptop = display(UUID().uuidString, "内建屏幕")
    let redmi = display(UUID().uuidString, "Redmi 27 NU")
    let msi = display(UUID().uuidString, "MSI MD342CQP", width: 3440)
    let hangzhou = [redmi, laptop, msi]
    let home = [laptop]
    // Even identically named and sized monitors at another desk must be isolated.
    let beijing = [display(UUID().uuidString, redmi.name), laptop, display(UUID().uuidString, msi.name, width: 3440)]
    let officeGroups = [group(3, msi), group(2, redmi)]
    let homeGroups = [group(1, laptop)]
    let otherGroups = [group(4, beijing[0])]

    store.save(officeGroups, displays: [])
    precondition(store.load(displays: []).isEmpty)
    store.save(homeGroups, displays: [display("", "未识别屏幕")])
    precondition(defaults.persistentDomain(forName: suite)?.isEmpty != false)
    store.save(officeGroups, displays: hangzhou)
    let officeKey = defaults.persistentDomain(forName: suite)!.keys.first!
    precondition(store.load(displays: home).isEmpty)
    store.save(homeGroups, displays: home)
    precondition(store.load(displays: beijing).isEmpty)
    store.save(otherGroups, displays: beijing)

    let reopened = WindowGroupProfiles(defaults: UserDefaults(suiteName: suite)!)
    let reconnected = [display(msi.id, msi.name, width: 1720), redmi, laptop]
    let restored = reopened.load(displays: reconnected)
    precondition(restored == officeGroups)
    precondition(reopened.load(displays: reconnected + [laptop]) == officeGroups)
    precondition(reopened.load(displays: [laptop, msi]).isEmpty)
    precondition(reopened.load(displays: hangzhou + [beijing[0]]).isEmpty)
    precondition(reopened.load(displays: home) == homeGroups)
    let exported = try PortableConfigurationCodec.encode(.init(windowGroups: restored))
    for screen in hangzhou {
        precondition(!officeKey.contains(screen.id))
        precondition(!String(decoding: exported, as: UTF8.self).contains(screen.id))
    }

    store.save([], displays: [])
    store.save([], displays: [display("", "未识别屏幕")] + home)
    store.save([group(0, msi)], displays: hangzhou)
    precondition(store.load(displays: hangzhou) == officeGroups)
    precondition(store.load(displays: home) == homeGroups)
    store.save([], displays: home)
    precondition(store.load(displays: home).isEmpty)
    precondition(store.load(displays: hangzhou) == officeGroups)
    precondition(store.load(displays: beijing) == otherGroups)

    let invalid = try JSONEncoder().encode(PortableConfiguration(windowGroups: [group(0, msi)]))
    for damaged in [Data("{".utf8), invalid, Data(count: PortableConfiguration.maxFileBytes + 1)] {
        defaults.set(damaged, forKey: officeKey)
        precondition(store.load(displays: hangzhou).isEmpty)
        precondition(store.load(displays: beijing) == otherGroups)
    }
    store.save(officeGroups, displays: reconnected)
    precondition(store.load(displays: hangzhou) == officeGroups)
    print("PASS: Hangzhou → home → Beijing → Hangzhou, per-display-set persistence, clearing, validation and export privacy")
}
