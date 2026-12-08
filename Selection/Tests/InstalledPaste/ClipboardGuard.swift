import AppKit

// Own the original bytes in a process that outlives the entire desktop driver.
// The child receives synthetic strings and a generation number only.
private struct BoardSnapshot {
    typealias Entry = (NSPasteboard.PasteboardType, Data)
    let items: [[Entry]]
    let generation: Int

    init(_ board: NSPasteboard) throws {
        generation = board.changeCount
        let supported: Set<String> = ["public.utf8-plain-text","public.utf16-external-plain-text",
            "public.utf16-plain-text","NSStringPboardType","public.rtf","public.rtfd","public.html",
            "public.tiff","public.png","public.jpeg","com.adobe.pdf","Apple HTML pasteboard type",
            "NeXT Rich Text Format v1.0 pasteboard type","NeXT RTFD pasteboard type","NeXT TIFF v4.0 pasteboard type"]
        var size = 0
        guard let existing = board.pasteboardItems else { throw GuardError.unsupported }
        items = try existing.map { item in
            try item.types.map { type in
                guard supported.contains(type.rawValue), let data = item.data(forType:type) else { throw GuardError.unsupported }
                size += data.count
                guard size <= 16 * 1024 * 1024 else { throw GuardError.unsupported }
                return (type, data)
            }
        }
        guard board.changeCount == generation else { throw GuardError.changed }
    }

    func restore(_ board: NSPasteboard, token: String, partialGeneration: Int? = nil) throws {
        let current = board.changeCount
        if current == generation { return }
        let known = ["old","body","input","custom","retained"].map { token + "-" + $0 }
        let ownPartialWrite = partialGeneration == current && (board.string(forType:.string) ?? "").isEmpty
        guard ownPartialWrite || board.string(forType:.string).map(known.contains) == true else {
            print("External clipboard change preserved.")
            return
        }
        let copies = try items.map { fields in
            let item = NSPasteboardItem()
            for (type,data) in fields {
                guard item.setData(data,forType:type) else { throw GuardError.restore }
            }
            return item
        }
        guard board.changeCount == current else { throw GuardError.changed }
        board.clearContents()
        guard copies.isEmpty || board.writeObjects(copies) else { throw GuardError.restore }
        let restored = board.pasteboardItems ?? []
        guard restored.count == items.count, zip(restored,items).allSatisfy({ item, fields in
            Set(item.types) == Set(fields.map { $0.0 }) && fields.allSatisfy { item.data(forType:$0.0) == $0.1 }
        }) else { throw GuardError.restore }
        print("Original system clipboard restored and verified byte-for-byte.")
    }
}

private enum GuardError: Error { case unsupported, changed, restore }

private func testRestoration() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString("prior", forType:.string)
    let snapshot = try BoardSnapshot(board)
    board.clearContents()
    board.setString("XToolsQAfixture-input", forType:.string) // stale output from a previous case
    try snapshot.restore(board, token:"XToolsQAfixture")
    precondition(board.string(forType:.string) == "prior")
    board.clearContents()
    board.setString("newer independent copy", forType:.string)
    try snapshot.restore(board, token:"XToolsQAfixture")
    precondition(board.string(forType:.string) == "newer independent copy")
}

private func run() throws -> Int32 {
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["--check-restoration"] { try testRestoration(); return 0 }
    guard let path = args.first else { return 2 }
    let root = URL(fileURLWithPath:path)
    let snapshot = args.contains("--observe") ? nil : try BoardSnapshot(.general)
    let token = "XToolsQA" + UUID().uuidString.replacingOccurrences(of:"-",with:"")
    var env = ProcessInfo.processInfo.environment
    // A short printable token fits inside the test editor. It is unique to this process pair.
    let sample = String(token.prefix(16))
    env["XTOOLS_PASTE_FIXTURE_TOKEN"] = sample
    if let snapshot { env["XTOOLS_PASTE_START_GENERATION"] = String(snapshot.generation) }
    let child = Process()
    child.executableURL = URL(fileURLWithPath:"/usr/bin/xcrun")
    child.arguments = ["swift","-"] + args
    child.standardInput = try FileHandle(forReadingFrom:URL(fileURLWithPath:"Driver.swift"))
    child.environment = env
    try child.run()
    child.waitUntilExit()
    if let snapshot {
        let partial = try? String(contentsOf:root.appendingPathComponent("clipboard-generation"),encoding:.utf8)
        try snapshot.restore(.general, token:sample, partialGeneration:partial.flatMap(Int.init))
    }
    return child.terminationStatus
}
do { exit(try run()) } catch { fputs("Clipboard protection stopped the acceptance run: \(error)\n", stderr); exit(2) }
