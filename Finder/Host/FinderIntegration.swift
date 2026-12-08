import AppKit
import Foundation

final class FinderIntegration: NSObject {
    static let shared = FinderIntegration()
    private var cutFiles: [CutFile] = []
    private var cutChangeCount: Int?
    private var moving = false
    private var terminationPending = false
    private let worker = DispatchQueue(label: "local.xtools.finder.move", qos: .userInitiated)

    func start() { NSApp.servicesProvider = self }

    func shouldTerminate() -> NSApplication.TerminateReply {
        guard moving else { return .terminateNow }
        terminationPending = true
        return .terminateLater
    }

    func handle(urls: [URL]) {
        let container = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers")
            .appendingPathComponent(FinderRequest.extensionID)
            .appendingPathComponent("Data/Library/Caches")
            .appendingPathComponent(FinderRequest.folderName)
        for url in urls where url.scheme == FinderRequest.scheme {
            do {
                guard let request = try FinderRequest.take(url, in: container) else { continue }
                try perform(request.command, urls: request.urls)
            } catch {
                present(error)
            }
        }
    }

    private func perform(_ command: FinderCommand, urls: [URL], fromExtension: Bool = true) throws {
        guard let first = urls.first else { throw FinderError("请选择一个文件或文件夹。") }
        switch command {
        case .copyPaths:
            try FinderActions.copyPaths(urls, to: .general)
        case .cut:
            let files = try FinderActions.prepareCut(urls, board: .general, finderPaste: fromExtension)
            cutFiles = fromExtension ? files : []
            cutChangeCount = fromExtension ? NSPasteboard.general.changeCount : nil
        case .newText, .newMarkdown, .newRTF:
            let folder = try FinderActions.directory(for: first)
            let file = try FinderActions.createDocument(command, in: folder)
            NSWorkspace.shared.activateFileViewerSelecting([file])
        case .favorite:
            guard let folder = favoriteDirectory(), NSWorkspace.shared.open(folder) else {
                throw FinderError("请先在 XTools 的 Finder 扩展设置中选择常用目录。")
            }
        case .copyTo, .moveTo:
            guard !moving else { throw FinderError("上一次文件操作仍在进行。") }
            let files = try urls.map(CutFile.init)
            let picker = NSOpenPanel()
            picker.canChooseDirectories = true
            picker.canChooseFiles = false
            picker.canCreateDirectories = true
            picker.title = command == .copyTo ? "选择复制目标" : "选择移动目标"
            picker.prompt = command == .copyTo ? "复制到这里" : "移动到这里"
            picker.directoryURL = favoriteDirectory() ?? (try? FinderActions.directory(for: first))
            NSApp.activate()
            guard picker.runModal() == .OK, let folder = picker.url else { return }
            transfer(files, to: folder, copy: command == .copyTo, generation: nil)
        case .terminal, .appleTerminal:
            let bundle = command == .terminal ? "com.googlecode.iterm2" : "com.apple.Terminal"
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
            else { throw FinderError("未找到所选终端应用。") }
            let folder = try FinderActions.directory(for: first)
            NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: .init()) { _, error in
                if let error { DispatchQueue.main.async { self.present(error) } }
            }
        case .paste:
            guard !moving else { throw FinderError("正在移动上一批文件。") }
            guard !cutFiles.isEmpty, let generation = cutChangeCount, generation == NSPasteboard.general.changeCount else {
                throw FinderError("请先在 Finder 中用 XTools 剪切文件。")
            }
            let folder = try FinderActions.directory(for: first)
            transfer(cutFiles, to: folder, copy: false, generation: generation)
        }
    }

    private func favoriteDirectory() -> URL? {
        guard let path = UserDefaults.standard.string(forKey: "finder.favoriteDirectory"), !path.isEmpty else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private func transfer(_ sources: [CutFile], to folder: URL, copy: Bool, generation: Int?) {
        moving = true
        worker.async {
            var completed = 0
            var failure: Error?
            do {
                try FinderActions.preflight(sources, to: folder)
                for file in sources {
                    if copy {
                        try FinderActions.copy(file, to: folder)
                    } else { try FinderActions.move(file, to: folder) }
                    completed += 1
                }
            } catch { failure = error }
            let remainder = Array(sources.dropFirst(completed))
            let result = failure
            DispatchQueue.main.async {
                self.moving = false
                if let generation, self.cutChangeCount == generation {
                    self.cutFiles = remainder
                    if remainder.isEmpty {
                        self.cutChangeCount = nil
                        if NSPasteboard.general.changeCount == generation { NSPasteboard.general.clearContents() }
                    }
                }
                if self.terminationPending {
                    self.terminationPending = false
                    NSApp.reply(toApplicationShouldTerminate: true)
                } else if let result { self.present(result) }
            }
        }
    }

    @objc(finderService:userData:error:)
    func finderService(_ board: NSPasteboard, userData: String?, error outError: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let name = userData, let command = FinderCommand(rawValue: name), [.copyPaths, .cut, .terminal].contains(command) else {
            outError.pointee = "无效的 Finder 服务。"
            return
        }
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        var urls = board.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        if urls.isEmpty, let legacy = board.propertyList(forType: .init("NSFilenamesPboardType")) as? [String] {
            urls = legacy.map { URL(fileURLWithPath: $0) }
        }
        do { try perform(command, urls: urls, fromExtension: false) }
        catch { outError.pointee = error.localizedDescription as NSString }
    }

    private func present(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Finder 操作未完成"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
