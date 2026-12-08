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
        let create = NSMenuItem(title: "新建文件", action: nil, keyEquivalent: "")
        let templates = NSMenu()
        for (command, selector) in [(FinderCommand.newText, background ? #selector(createTextHere(_:)) : #selector(createText(_:))), (.newMarkdown, background ? #selector(createMarkdownHere(_:)) : #selector(createMarkdown(_:))), (.newRTF, background ? #selector(createRTFHere(_:)) : #selector(createRTF(_:)))] {
            let item = NSMenuItem(title: command.title, action: selector, keyEquivalent: "")
            item.target = self
            templates.addItem(item)
        }
        create.submenu = templates
        submenu.addItem(create)
        submenu.addItem(.separator())
        add(.copyPaths, background ? #selector(copyContainer(_:)) : #selector(copyItems(_:)))
        if !background {
            add(.cut, #selector(cutItems(_:)))
            add(.copyTo, #selector(copyToFolder(_:)))
            add(.moveTo, #selector(moveToFolder(_:)))
        }
        add(.paste, background ? #selector(pasteInContainer(_:)) : #selector(pasteInItem(_:)),
            enabled: NSPasteboard.general.availableType(from: [.init("local.xtools.cut")]) != nil)
        submenu.addItem(.separator())
        add(.terminal, background ? #selector(terminalInContainer(_:)) : #selector(terminalInItem(_:)))
        add(.appleTerminal, background ? #selector(systemTerminalInContainer(_:)) : #selector(systemTerminalInItem(_:)))
        add(.favorite, #selector(openFavorite(_:)))
        group.submenu = submenu
        menu.addItem(group)
        return menu
    }

    @objc private func createText(_ sender: Any?) { run(.newText) }
    @objc private func createMarkdown(_ sender: Any?) { run(.newMarkdown) }
    @objc private func createRTF(_ sender: Any?) { run(.newRTF) }
    @objc private func createTextHere(_ sender: Any?) { run(.newText, container: true) }
    @objc private func createMarkdownHere(_ sender: Any?) { run(.newMarkdown, container: true) }
    @objc private func createRTFHere(_ sender: Any?) { run(.newRTF, container: true) }
    @objc private func copyToFolder(_ sender: Any?) { run(.copyTo) }
    @objc private func moveToFolder(_ sender: Any?) { run(.moveTo) }
    @objc private func systemTerminalInContainer(_ sender: Any?) { run(.appleTerminal, container: true) }
    @objc private func systemTerminalInItem(_ sender: Any?) { run(.appleTerminal) }
    @objc private func openFavorite(_ sender: Any?) { run(.favorite, container: true) }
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
