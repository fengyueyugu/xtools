import Foundation

struct FinderTransfer: Identifiable {
    enum Status: String { case pending = "待处理", completed = "已完成", failed = "失败" }
    struct Item: Identifiable {
        let file: CutFile
        var status = Status.pending
        var id: URL { file.url }
    }

    let id = UUID()
    let folder: URL
    let copy: Bool
    let generation: Int?
    private(set) var items: [Item]
    private(set) var issue: String?
    var completedCount: Int { items.filter { $0.status == .completed }.count }
    var remaining: [CutFile] { items.compactMap { $0.status == .completed ? nil : $0.file } }
    var title: String { copy ? "复制文件" : "移动文件" }

    init(_ files: [CutFile], to folder: URL, copy: Bool, generation: Int? = nil) {
        self.folder = folder
        self.copy = copy
        self.generation = generation
        items = files.map { Item(file: $0) }
    }

    /// The first failed item stops the attempt. Retrying the returned receipt keeps
    /// the original source identities and only touches items that have not completed.
    func execute(afterEach: (Int) -> Void = { _ in }) -> Self {
        var receipt = self
        receipt.issue = nil
        let todo = items.indices.filter { items[$0].status != .completed }
        for index in todo { receipt.items[index].status = .pending }
        var affected: Int?
        do {
            try FinderActions.preflight(todo.map { items[$0].file }, to: folder) { affected = todo[$0] }
            for (offset, index) in todo.enumerated() {
                affected = index
                if copy { try FinderActions.copy(items[index].file, to: folder) }
                else { try FinderActions.move(items[index].file, to: folder) }
                receipt.items[index].status = .completed
                afterEach(offset + 1)
            }
        } catch {
            receipt.issue = Self.describe(error)
            if let affected { receipt.items[affected].status = .failed }
        }
        return receipt
    }

    static func describe(_ error: Error) -> String {
        if let custom = error as? FinderError { return custom.message }
        let error = error as NSError
        if let posix = error.userInfo[NSUnderlyingErrorKey] as? NSError, posix.domain == NSPOSIXErrorDomain {
            return describe(posix)
        }
        let posix = error.domain == NSPOSIXErrorDomain
        let cocoa = error.domain == NSCocoaErrorDomain
        if (posix && error.code == EEXIST) || (cocoa && error.code == NSFileWriteFileExistsError) {
            return "目标出现同名项目。请更名或移走现有项目，再重试未完成项。"
        }
        if (posix && [Int(EACCES),Int(EPERM),Int(EROFS)].contains(error.code)) ||
            (cocoa && [NSFileReadNoPermissionError, NSFileWriteNoPermissionError, NSFileWriteVolumeReadOnlyError].contains(error.code)) {
            return "源或目标目录权限不足。请检查读取、写入权限和磁盘的只读状态。"
        }
        if (posix && error.code == ENOSPC) || (cocoa && error.code == NSFileWriteOutOfSpaceError) {
            return "目标卷空间不足。请释放空间后重试。"
        }
        if (posix && error.code == ENOENT) || (cocoa && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code)) {
            return "源或目标已不在原位置。请恢复路径，或在 Finder 中重新选择项目。"
        }
        return error.localizedDescription
    }
}
