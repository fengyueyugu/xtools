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
        let hidden = FinderMenuPreferences.refresh()
        let background = kind == .contextualMenuForContainer
        let menu = NSMenu()
        let group = NSMenuItem(title: "XTools", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        func add(_ command: FinderCommand, _ selector: Selector) {
            guard !hidden.contains(command.rawValue) else { return }
            let item = NSMenuItem(title: command.title, action: selector, keyEquivalent: "")
            item.target = self
            submenu.addItem(item)
        }
        let create = NSMenuItem(title: "新建文件", action: nil, keyEquivalent: "")
        let templates = NSMenu()
        let formats: [(FinderCommand, Selector, Selector)] = [
            (.newText, #selector(createText(_:)), #selector(createTextHere(_:))),
            (.newMarkdown, #selector(createMarkdown(_:)), #selector(createMarkdownHere(_:))),
            (.newRTF, #selector(createRTF(_:)), #selector(createRTFHere(_:))),
            (.newWord, #selector(createWord(_:)), #selector(createWordHere(_:))),
            (.newExcel, #selector(createExcel(_:)), #selector(createExcelHere(_:))),
            (.newSlides, #selector(createSlides(_:)), #selector(createSlidesHere(_:))),
            (.newCSV, #selector(createCSV(_:)), #selector(createCSVHere(_:))),
            (.newJSON, #selector(createJSON(_:)), #selector(createJSONHere(_:))),
            (.newHTML, #selector(createHTML(_:)), #selector(createHTMLHere(_:))),
            (.newXML, #selector(createXML(_:)), #selector(createXMLHere(_:))),
            (.newYAML, #selector(createYAML(_:)), #selector(createYAMLHere(_:))),
            (.newPython, #selector(createPython(_:)), #selector(createPythonHere(_:))),
            (.newJavaScript, #selector(createJavaScript(_:)), #selector(createJavaScriptHere(_:))),
            (.newSwift, #selector(createSwift(_:)), #selector(createSwiftHere(_:)))
        ]
        for (command, selected, container) in formats where !hidden.contains(command.rawValue) {
            let item = NSMenuItem(title: command.title, action: background ? container : selected, keyEquivalent: "")
            item.target = self
            templates.addItem(item)
        }
        if !templates.items.isEmpty {
            create.submenu = templates
            submenu.addItem(create)
        }
        let startOfActions = submenu.numberOfItems
        add(.copyPaths, background ? #selector(copyContainer(_:)) : #selector(copyItems(_:)))
        add(.copyNames, background ? #selector(copyContainerName(_:)) : #selector(copyNames(_:)))
        add(.copyURLs, background ? #selector(copyContainerURL(_:)) : #selector(copyURLs(_:)))
        if !background {
            add(.cut, #selector(cutItems(_:)))
            add(.copyTo, #selector(copyToFolder(_:)))
            add(.moveTo, #selector(moveToFolder(_:)))
            add(.stageForShelf, #selector(stageForShelfItems(_:)))
        }
        add(.paste, background ? #selector(pasteInContainer(_:)) : #selector(pasteInItem(_:)))
        if startOfActions > 0 && submenu.numberOfItems > startOfActions { submenu.insertItem(.separator(), at: startOfActions) }
        let startOfOpen = submenu.numberOfItems
        add(.terminal, background ? #selector(terminalInContainer(_:)) : #selector(terminalInItem(_:)))
        add(.appleTerminal, background ? #selector(systemTerminalInContainer(_:)) : #selector(systemTerminalInItem(_:)))
        add(.openInCode, background ? #selector(codeInContainer(_:)) : #selector(codeInItem(_:)))
        if startOfOpen > 0 && submenu.numberOfItems > startOfOpen { submenu.insertItem(.separator(), at: startOfOpen) }
        guard !submenu.items.isEmpty else { return nil }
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
    @objc private func createWord(_ sender: Any?) { run(.newWord) }
    @objc private func createWordHere(_ sender: Any?) { run(.newWord, container: true) }
    @objc private func createExcel(_ sender: Any?) { run(.newExcel) }
    @objc private func createExcelHere(_ sender: Any?) { run(.newExcel, container: true) }
    @objc private func createSlides(_ sender: Any?) { run(.newSlides) }
    @objc private func createSlidesHere(_ sender: Any?) { run(.newSlides, container: true) }
    @objc private func createCSV(_ sender: Any?) { run(.newCSV) }
    @objc private func createCSVHere(_ sender: Any?) { run(.newCSV, container: true) }
    @objc private func createJSON(_ sender: Any?) { run(.newJSON) }
    @objc private func createJSONHere(_ sender: Any?) { run(.newJSON, container: true) }
    @objc private func createHTML(_ sender: Any?) { run(.newHTML) }
    @objc private func createHTMLHere(_ sender: Any?) { run(.newHTML, container: true) }
    @objc private func createXML(_ sender: Any?) { run(.newXML) }
    @objc private func createXMLHere(_ sender: Any?) { run(.newXML, container: true) }
    @objc private func createYAML(_ sender: Any?) { run(.newYAML) }
    @objc private func createYAMLHere(_ sender: Any?) { run(.newYAML, container: true) }
    @objc private func createPython(_ sender: Any?) { run(.newPython) }
    @objc private func createPythonHere(_ sender: Any?) { run(.newPython, container: true) }
    @objc private func createJavaScript(_ sender: Any?) { run(.newJavaScript) }
    @objc private func createJavaScriptHere(_ sender: Any?) { run(.newJavaScript, container: true) }
    @objc private func createSwift(_ sender: Any?) { run(.newSwift) }
    @objc private func createSwiftHere(_ sender: Any?) { run(.newSwift, container: true) }
    @objc private func copyNames(_ sender: Any?) { run(.copyNames) }
    @objc private func copyContainerName(_ sender: Any?) { run(.copyNames, container: true) }
    @objc private func copyURLs(_ sender: Any?) { run(.copyURLs) }
    @objc private func copyContainerURL(_ sender: Any?) { run(.copyURLs, container: true) }
    @objc private func codeInItem(_ sender: Any?) { run(.openInCode) }
    @objc private func codeInContainer(_ sender: Any?) { run(.openInCode, container: true) }
    @objc private func copyToFolder(_ sender: Any?) { run(.copyTo) }
    @objc private func moveToFolder(_ sender: Any?) { run(.moveTo) }
    @objc private func systemTerminalInContainer(_ sender: Any?) { run(.appleTerminal, container: true) }
    @objc private func systemTerminalInItem(_ sender: Any?) { run(.appleTerminal) }
    @objc private func copyItems(_ sender: Any?) { run(.copyPaths) }
    @objc private func copyContainer(_ sender: Any?) { run(.copyPaths, container: true) }
    @objc private func cutItems(_ sender: Any?) { run(.cut) }
    @objc private func stageForShelfItems(_ sender: Any?) {
        let selected = finder.selectedItemURLs() ?? []
        guard !selected.isEmpty else { return }
        run(.stageForShelf)
    }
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
            let trigger = try FinderBridge.address(for: request)
            let host = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let config = NSWorkspace.OpenConfiguration()
            config.activates = command == .copyTo || command == .moveTo
            config.addsToRecentItems = false
            NSWorkspace.shared.open([trigger], withApplicationAt: host, configuration: config) { _, error in
                if let error {
                    DispatchQueue.main.async { self.report(error) }
                }
            }
        } catch {
            report(error)
        }
    }

    private func report(_ error: Error) {
        NSLog("XTools Finder action failed: %@", error.localizedDescription)
        let alert = NSAlert()
        alert.messageText = "Finder 操作未发出"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}
