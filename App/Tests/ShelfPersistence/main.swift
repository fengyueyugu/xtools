import AppKit

@main @MainActor
struct ShelfPersistenceTests {
    static let fm = FileManager.default
    static let note = "  校对文字\n第二行\n"
    static let payload = Data("Finder fixture".utf8)

    static func expect(_ ok: Bool, _ description: String) {
        if !ok {
            print("FAIL: \(description)")
            exit(1)
        }
    }

    static func sample() throws -> CaptureResult {
        let context = try CaptureRaster.context(width: 32, height: 19)
        context.setFillColor(CGColor(gray: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        return CaptureResult(image: context.makeImage()!, mode: .area, format: "png", file: nil, displayID: nil)
    }

    static func permissions(_ url: URL) throws -> Int {
        let attributes = try fm.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    // Keep expectations outside the shelf. The next process must recover from disk alone.
    struct Receipt: Codable {
        let ids: [UUID]
        let resultID: UUID
        let revision: UUID
        let png: Data
    }

    static func seed(_ root: URL) async throws {
        let dir = root.appendingPathComponent("shelf")
        let source = root.appendingPathComponent("source.txt")
        try payload.write(to: source)
        let store = ShelfStore(persistentDirectory: dir)
        let first = try store.addFinderFiles([source])[0]
        let result = try sample()
        let image = try await store.stage(result, text: note)
        expect(store.items.count == 3 && store.items.first?.id == first.id, "Finder + PNG + OCR staged")
        expect(store.storageIssue == nil && store.updateBlockingCount == 0, "durable entries must allow updates")
        let receipt = Receipt(ids: store.items.map(\.id), resultID: result.id, revision: result.revision,
                              png: try Data(contentsOf: image.fileURL))
        try JSONEncoder().encode(receipt).write(to: root.appendingPathComponent("receipt.json"))
        store.cleanupSession()
    }

    static func reopen(_ root: URL) async throws {
        let dir = root.appendingPathComponent("shelf")
        let source = root.appendingPathComponent("source.txt")
        let receipt = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: root.appendingPathComponent("receipt.json")))
        let store = ShelfStore(persistentDirectory: dir)
        let rows = store.validatedItems()
        expect(rows.map(\.id) == receipt.ids, "restored rows and order must match after process exit")
        expect(store.storageIssue == nil && store.updateBlockingCount == 0, "restored rows must allow updates")
        expect(try permissions(dir) == 0o700, "private shelf directory")
        expect(try permissions(dir.appendingPathComponent("index.json")) == 0o600, "private index")
        expect(try permissions(rows[1].fileURL) == 0o600 && permissions(rows[2].fileURL) == 0o600, "private PNG and OCR")
        expect(rows[0].fileURL.path == source.path && rows[0].captureID == nil, "Finder source remains a reference")
        expect(try store.addFinderFiles([source])[0].id == rows[0].id && store.items.count == 3, "Finder dedup after reopen")
        expect(try Data(contentsOf: rows[1].fileURL) == receipt.png, "PNG bytes survive")
        expect(try rows[2].isNote && Data(contentsOf: rows[2].fileURL) == Data(note.utf8), "OCR whitespace survives")
        let pin = try await store.imageForPin(id: rows[1].id)
        expect(pin.id == receipt.resultID && pin.revision == receipt.revision && store.containsImage(pin), "pin revision restored")
        store.remove(ids: [rows[0].id])
        store.cleanupSession()

        let remaining = ShelfStore(persistentDirectory: dir)
        expect(remaining.validatedItems().map(\.id) == Array(receipt.ids.dropFirst()), "removal survives restart")
        remaining.clear()
        remaining.cleanupSession()
        expect(ShelfStore(persistentDirectory: dir).items.isEmpty, "clear survives restart")
        expect(!rows.dropFirst().contains { fm.fileExists(atPath: $0.fileURL.path) }, "clear removes owned files")
        expect(try Data(contentsOf: source) == payload, "clear must leave the Finder source intact")
        print("PASS cross-process restore, order, permissions, PNG/OCR, pin, Finder dedup, remove and clear")
    }

    static func staleRevision(_ root: URL) async throws {
        let dir = root.appendingPathComponent("revisions")
        let store = ShelfStore(persistentDirectory: dir)
        let original = try sample()
        try await store.stage(original, text: note)
        let edited = CaptureResult(id: original.id, image: original.image, mode: .area,
                                   format: "png", file: nil, displayID: nil, isEdited: true)
        store.invalidateEarlierVersions(of: edited)
        store.cleanupSession()
        let reopened = ShelfStore(persistentDirectory: dir)
        expect(reopened.validatedItems().isEmpty && !reopened.containsImage(original), "old image and OCR must stay invalid")
        try await reopened.stage(edited)
        reopened.cleanupSession()
        let latest = ShelfStore(persistentDirectory: dir)
        expect(latest.validatedItems().count == 1 && latest.containsImage(edited), "new image survives without old OCR")
        print("PASS obsolete image and text cannot return after a revision")
    }

    static func replacedFiles(_ root: URL) throws {
        let dir = root.appendingPathComponent("replaced")
        let missing = root.appendingPathComponent("missing.txt")
        let changed = root.appendingPathComponent("changed.txt")
        let link = root.appendingPathComponent("link.txt")
        let target = root.appendingPathComponent("target.txt")
        for url in [missing, changed, link, target] { try payload.write(to: url) }
        let store = ShelfStore(persistentDirectory: dir)
        try store.addFinderFiles([missing, changed, link])
        let image = try store.addCapture(sample()).fileURL
        let imageLink = try store.addCapture(sample()).fileURL
        store.cleanupSession()

        try fm.removeItem(at: missing)
        for file in [changed, image] { try payload.write(to: file, options: .atomic) }
        for file in [link, imageLink] {
            try fm.removeItem(at: file)
            try fm.createSymbolicLink(at: file, withDestinationURL: target)
        }
        let restored = ShelfStore(persistentDirectory: dir)
        expect(restored.validatedItems().isEmpty, "missing, replaced and symlinked paths cannot be delivered")
        restored.clear()
        restored.cleanupSession()
        for file in [changed, image, target] {
            expect(try Data(contentsOf: file) == payload, "clear cannot remove replacements or link targets")
        }
        expect(try fm.destinationOfSymbolicLink(atPath: link.path) == target.path, "Finder symlink untouched")
        print("PASS stale references, replaced files and symlink targets protected")
    }

    static func damagedIndex(_ root: URL) throws {
        let dir = root.appendingPathComponent("damaged")
        let store = ShelfStore(persistentDirectory: dir)
        let url = try store.addCapture(sample()).fileURL
        let png = try Data(contentsOf: url)
        store.cleanupSession()
        let index = dir.appendingPathComponent("index.json")
        let json = try String(contentsOf: index, encoding: .utf8)
        let escaped = json.replacingOccurrences(of: url.lastPathComponent, with: "../source.txt")
        expect(escaped != json, "generated filename is present in the manifest")
        for corrupt in [Data("{broken".utf8), Data(escaped.utf8)] {
            try corrupt.write(to: index)
            let reopened = ShelfStore(persistentDirectory: dir)
            expect(reopened.storageIssue != nil && reopened.validatedItems().isEmpty, "damaged index must be reported")
            reopened.cleanupSession()
            expect(try Data(contentsOf: index) == corrupt && Data(contentsOf: url) == png, "damaged index and files preserved")
        }
        print("PASS malformed and unsafe indexes reported without overwriting data")
    }

    static func conflictingSave(_ root: URL) throws {
        let dir = root.appendingPathComponent("conflict")
        let writer = ShelfStore(persistentDirectory: dir)
        let stale = ShelfStore(persistentDirectory: dir)
        let image = try writer.addCapture(sample())
        let files = try Set(fm.contentsOfDirectory(atPath: dir.path))
        let another = try sample()
        do {
            try stale.addCapture(another)
            expect(false, "stale writer cannot overwrite a newer index")
        } catch {
            expect(stale.items.isEmpty, "failed writes must not publish rows")
        }
        stale.cleanupSession()
        writer.cleanupSession()
        expect(try Set(fm.contentsOfDirectory(atPath: dir.path)) == files, "failed save cleans up only its own files")
        let restored = ShelfStore(persistentDirectory: dir)
        expect(restored.validatedItems().map(\.id) == [image.id], "latest committed data preserved")
        print("PASS concurrent writer conflict and rollback")
    }

    static func conflictingEdit(_ root: URL) async throws {
        let dir = root.appendingPathComponent("edit-conflict")
        let owner = ShelfStore(persistentDirectory: dir)
        let original = try sample()
        try await owner.stage(original, text: note)
        let editor = ShelfStore(persistentDirectory: dir)
        try owner.addCapture(sample())
        let edited = CaptureResult(id: original.id, image: original.image, mode: .area,
                                   format: "png", file: nil, displayID: nil, isEdited: true)
        editor.invalidateEarlierVersions(of: edited)
        expect(editor.storageIssue != nil && editor.validatedItems().isEmpty, "failed redaction is visible and cannot be delivered locally")
        let reopened = ShelfStore(persistentDirectory: dir)
        expect(reopened.validatedItems().count == 3, "a stale editor must not delete files still owned by the current index")
        print("PASS conflicting editor cannot delete another session's committed files")
    }

    static func pendingWrite(_ root: URL) async throws {
        let dir = root.appendingPathComponent("pending")
        let store = ShelfStore(persistentDirectory: dir)
        let result = try sample()
        let gate = DispatchSemaphore(value: 0)
        let started = AsyncStream<Void>.makeStream()
        let blocker = Task.detached {
            try await CaptureWorker.shared.run {
                started.continuation.yield()
                _ = gate.wait(timeout: .now() + 5)
            }
        }
        for await _ in started.stream { break }
        let stage = Task { try await store.stage(result, text: note) }
        for _ in 0..<100 where !store.hasPendingWrites { await Task.yield() }
        expect(store.hasPendingWrites, "wait for the encoder")
        store.clear()
        expect(store.updateBlockingCount == 1 && store.hasPendingWrites, "clear cannot let an unfinished write escape the exit guard")
        gate.signal()
        try await blocker.value
        do {
            _ = try await stage.value
            expect(false, "cleared job cannot publish")
        } catch ShelfError.staleRevision {}
        expect(store.isEmpty && store.updateBlockingCount == 0, "cleared write drains")
        expect(try fm.contentsOfDirectory(atPath: dir.path).isEmpty, "cleared write leaves no PNG or OCR files")
        print("PASS clearing a pending delivery keeps exit blocked until cleanup finishes")
    }

    static func volumeChange(_ root: URL) throws {
        let url = root.appendingPathComponent("source.txt")
        var info = stat()
        expect(lstat(url.path, &info) == 0, "volume fixture exists")
        let key = try ShelfFileIdentity(regularFileURL: url).key
        info.st_dev ^= 1
        let remounted = ShelfFileIdentity.Key(info, at: url)
        let hasStableVolume = try url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString != nil
        expect((remounted == key) == hasStableVolume, "use a stable volume UUID when a device number changes")
        print("PASS simulated device number change and volume identity")
    }

    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL
        if CommandLine.arguments[2] == "seed" {
            try await seed(root)
            return
        }
        try await reopen(root)
        try await staleRevision(root)
        try replacedFiles(root)
        try damagedIndex(root)
        try conflictingSave(root)
        try volumeChange(root)
        try await pendingWrite(root)
        try await conflictingEdit(root)
    }
}
