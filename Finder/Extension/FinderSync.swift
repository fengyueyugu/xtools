import AppKit
import FinderSync

@objc(XToolsFinderSync)
final class XToolsFinderSync: FIFinderSync {
    private let finder = FIFinderSyncController.default()

    override init() {
        super.init()
        updateVolumes()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(self, selector: #selector(updateVolumes), name: name, object: nil)
        }
    }

    @objc private func updateVolumes() {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []
        finder.directoryURLs = Set(volumes + [URL(fileURLWithPath: "/", isDirectory: true)])
    }

    override func menu(for kind: FIMenuKind) -> NSMenu? {
        guard kind != .toolbarItemMenu, let target = finder.targetedURL(), target.isFileURL else { return nil }
        let background = kind == .contextualMenuForContainer
        let menu = NSMenu()
        let group = NSMenuItem(title: "XTools", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        func add(_ command: FinderCommand, _ selector: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: command.title, action: selector, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            submenu.addItem(item)
        }
        add(.copyPaths, background ? #selector(copyContainer(_:)) : #selector(copyItems(_:)))
        if !background { add(.cut, #selector(cutItems(_:))) }
        add(.paste, background ? #selector(pasteInContainer(_:)) : #selector(pasteInItem(_:)),
            enabled: NSPasteboard.general.availableType(from: [.init("local.xtools.cut")]) != nil)
        submenu.addItem(.separator())
        add(.terminal, background ? #selector(terminalInContainer(_:)) : #selector(terminalInItem(_:)))
        group.submenu = submenu
        menu.addItem(group)
        return menu
    }

    @objc private func copyItems(_ sender: Any?) { run(.copyPaths) }
    @objc private func copyContainer(_ sender: Any?) { run(.copyPaths, container: true) }
    @objc private func cutItems(_ sender: Any?) { run(.cut) }
    @objc private func pasteInItem(_ sender: Any?) { run(.paste) }
    @objc private func pasteInContainer(_ sender: Any?) { run(.paste, container: true) }
    @objc private func terminalInItem(_ sender: Any?) { run(.terminal) }
    @objc private func terminalInContainer(_ sender: Any?) { run(.terminal, container: true) }

    private func run(_ command: FinderCommand, container: Bool = false) {
        let selected = container ? [] : (finder.selectedItemURLs() ?? [])
        let urls = selected.isEmpty ? finder.targetedURL().map { [$0] } ?? [] : selected
        guard !urls.isEmpty else {
            NSLog("XTools Finder has no active selection for %@", command.rawValue)
            return
        }
        let request = FinderRequest(command: command, urls: urls)
        do {
            let cache = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let trigger = try request.store(in: cache.appendingPathComponent(FinderRequest.folderName))
            let host = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            NSWorkspace.shared.open([trigger], withApplicationAt: host, configuration: config) { _, error in
                if let error { NSLog("XTools Finder could not contact its host: %@", error.localizedDescription) }
            }
        } catch {
            NSLog("XTools Finder could not queue the action: %@", error.localizedDescription)
            NSSound.beep()
        }
    }
}
