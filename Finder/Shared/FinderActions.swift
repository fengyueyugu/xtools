import AppKit
import Darwin

struct FinderError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct CutFile {
    let url: URL
    let device: dev_t
    let inode: ino_t
    let birth: timespec

    init(_ url: URL) throws {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.contains("\0"), url.path != "/" else {
            throw FinderError("请选择一个文件或文件夹。")
        }
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                          userInfo: [NSFilePathErrorKey: url.path])
        }
        self.url = url
        device = info.st_dev
        inode = info.st_ino
        birth = info.st_birthtimespec
    }

    func validate() throws {
        let current = try CutFile(url)
        guard device == current.device, inode == current.inode, birth.tv_sec == current.birth.tv_sec, birth.tv_nsec == current.birth.tv_nsec else {
            throw FinderError("“\(url.lastPathComponent)”已被替换，请重新剪切。")
        }
    }
}

enum FinderActions {
    static func directory(for url: URL) throws -> URL {
        guard url.isFileURL, !url.path.contains("\0") else { throw FinderError("目录路径无效。") }
        var info = stat()
        guard stat(url.path, &info) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
        }
        return (info.st_mode & S_IFMT) == S_IFDIR ? url : url.deletingLastPathComponent()
    }

    static func copyPaths(_ urls: [URL], to board: NSPasteboard) throws {
        guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { throw FinderError("请选择文件或文件夹。") }
        board.clearContents()
        guard board.setString(urls.map(\.path).joined(separator: "\n"), forType: .string) else {
            throw FinderError("系统剪贴板暂时不可用。")
        }
    }

    static func prepareCut(_ urls: [URL], board: NSPasteboard, finderPaste: Bool = true) throws -> [CutFile] {
        guard !urls.isEmpty else { throw FinderError("请选择要剪切的文件。") }
        let files = try urls.map(CutFile.init)
        let items: [NSPasteboardItem] = urls.map { url in
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            if finderPaste { item.setString("1", forType: .init("local.xtools.cut")) }
            return item
        }
        board.clearContents()
        guard board.writeObjects(items) else { throw FinderError("剪切信息写入剪贴板失败。") }
        return files
    }

    static func preflight(_ sources: [CutFile], to folder: URL, checking: (Int) -> Void = { _ in }) throws {
        var isDirectory: ObjCBool = false
        guard folder.isFileURL, FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { throw FinderError("目标文件夹不存在。") }
        let caseSensitive = (try? folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames ?? false
        let destination = folder.resolvingSymlinksInPath().standardizedFileURL.path
        var names = Set<String>()
        for (index, source) in sources.enumerated() {
            checking(index)
            try source.validate()
            let name = source.url.lastPathComponent
            let normalized = name.precomposedStringWithCanonicalMapping
            guard names.insert(caseSensitive ? normalized : normalized.lowercased()).inserted else {
                throw FinderError("选择中有多个同名的“\(name)”。")
            }
            var existing = stat()
            let target = folder.appendingPathComponent(name)
            if lstat(target.path, &existing) == 0 {
                throw FinderError("目标存在同名项目“\(name)”。请更名或移走现有项目后重试。")
            }
            let lookupError = errno
            guard lookupError == ENOENT else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(lookupError),
                              userInfo: [NSFilePathErrorKey: target.path])
            }
            var src = stat()
            if lstat(source.url.path, &src) == 0, (src.st_mode & S_IFMT) == S_IFDIR {
                let original = source.url.resolvingSymlinksInPath().standardizedFileURL.path
                guard destination != original, !destination.hasPrefix(original + "/") else {
                    throw FinderError("文件夹不能移到自身内部。")
                }
            }
        }
    }

    static func createDocument(_ kind: FinderCommand, in folder: URL) throws -> URL {
        guard let template = kind.template else { throw FinderError("不支持此文档类型。") }
        let contents = try template.contents()
        let ext = template.ext
        for number in 1...10000 {
            let name = number == 1 ? "未命名" : "未命名 " + String(number)
            let file = folder.appendingPathComponent(name).appendingPathExtension(ext)
            do {
                try contents.write(to: file, options: .withoutOverwriting)
                return file
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
                continue
            }
        }
        throw FinderError("目录中的未命名文件过多，请调整文件名。")
    }

    static func copy(_ source: CutFile, to folder: URL) throws {
        try source.validate()
        let fm = FileManager.default
        let staging = folder.appendingPathComponent(".xtools-copy-" + UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let complete = staging.appendingPathComponent(source.url.lastPathComponent)
        try fm.copyItem(at: source.url, to: complete)
        try source.validate()
        try move(CutFile(complete), to: folder)
    }

    static func move(_ source: CutFile, to folder: URL) throws {
        try source.validate()
        let target = folder.appendingPathComponent(source.url.lastPathComponent)
        guard renamex_np(source.url.path, target.path, UInt32(RENAME_EXCL)) != 0 else { return }
        let failure = errno
        if failure == EXDEV || failure == ENOTSUP {
            // Foundation supports volume boundaries, symbolic links and existing-destination errors.
            try FileManager.default.moveItem(at: source.url, to: target)
        } else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure),
                          userInfo: [NSFilePathErrorKey: target.path])
        }
    }
}
