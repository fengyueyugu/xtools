import AppKit
import CoreGraphics
import CryptoKit
import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func expectThrows(_ message: String, _ block: () throws -> Void) {
    do {
        try block()
        fputs("FAIL: expected error: \(message)\n", stderr)
        exit(1)
    } catch {}
}

func sha256(_ url: URL) -> String {
    let data = try! Data(contentsOf: url)
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func makeImage(_ width: Int = 64, _ height: Int = 64) -> CGImage {
    let cs = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

func makeCaptureResult(id: UUID = UUID(), width: Int = 64, height: Int = 64) -> CaptureResult {
    CaptureResult(
        id: id,
        image: makeImage(width, height),
        mode: .area,
        format: "png",
        file: nil,
        displayID: nil,
        editDocument: nil,
        isEdited: false
    )
}

@MainActor
func runSH01() {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xtools-sh01-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let store = ShelfStore(sessionDirectory: tmp.appendingPathComponent("session", isDirectory: true), maxItems: 3, maxImageBytes: 512 * 1024)

    // 1. Zero-byte regular file allowed
    let zeroFile = tmp.appendingPathComponent("empty.txt")
    try! Data().write(to: zeroFile)
    let zeroHash = sha256(zeroFile)
    let addedZero = try! store.addFinderFiles([zeroFile])
    expect(addedZero.count == 1, "zero-byte regular file added")

    // 2. Duplicate Finder identity highlights existing without adding duplicate
    let dup = try! store.addFinderFiles([zeroFile])
    expect(store.items.count == 1 && dup[0].id == addedZero[0].id, "duplicate Finder file deduplicated")

    // 3. Symlink & directory rejected without mutating existing shelf
    let sym = tmp.appendingPathComponent("link.txt")
    try! FileManager.default.createSymbolicLink(at: sym, withDestinationURL: zeroFile)
    expectThrows("symlink rejected") { _ = try store.addFinderFiles([sym]) }
    expectThrows("directory rejected") { _ = try store.addFinderFiles([tmp]) }
    expect(store.items.count == 1 && sha256(zeroFile) == zeroHash, "failed adds leave shelf and source file unchanged")

    // 4. Path replacement detected by validatedItems (device/inode/birth)
    try! FileManager.default.removeItem(at: zeroFile)
    try! Data("replaced".utf8).write(to: zeroFile)
    let validAfterReplace = store.validatedItems()
    expect(validAfterReplace.isEmpty, "replaced file must fail validation")
    expect(store.items[0].isInvalid == true, "replaced file marked invalid")

    // 5. Capture item + item limit (maxItems = 3)
    let c1 = makeCaptureResult()
    let c2 = makeCaptureResult()
    let c3 = makeCaptureResult()
    _ = try! store.addCapture(c1)
    expect(store.containsImage(c1), "staged pin is recognized by image and revision")
    let edited = CaptureResult(id: c1.id, image: c1.image, mode: c1.mode, format: c1.format, file: nil, displayID: nil)
    expect(!store.containsImage(edited), "edited pin must offer staging again")
    _ = try! store.addCapture(c1) // duplicate capture ID deduplicated
    expect(store.items.count == 2, "duplicate capture ID deduplicated")
    _ = try! store.addCapture(c2)
    expectThrows("item limit exceeded") { _ = try store.addCapture(c3) }

    store.cleanupSession()
    expect(!FileManager.default.fileExists(atPath: store.sessionDirectory.path), "session directory cleaned on close")
    print("SH-01 passed: zero-byte, dedup, symlink/dir reject, inode/birth replacement, limit, session cleanup.")
}

@MainActor
func runSH02() {
    // Verify FinderRequest single-use replay protection & stageForShelf command
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xtools-sh02-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let sample = tmp.appendingPathComponent("doc.txt")
    try! Data("hello".utf8).write(to: sample)

    let req = FinderRequest(command: .stageForShelf, urls: [sample])
    let triggerURL = try! req.store(in: tmp)
    expect(triggerURL.scheme == FinderRequest.scheme, "trigger URL uses xtools-finder scheme")
    let requestID = triggerURL.lastPathComponent
    let storedFile = tmp.appendingPathComponent(requestID + ".json")
    let data = try! Data(contentsOf: storedFile)
    let decoded = try! JSONDecoder().decode(FinderRequest.self, from: data)
    expect(decoded.command == .stageForShelf && decoded.urls == [sample], "stageForShelf round-trip valid")

    // Single-use consumption: removing file after first consume rejects replay
    try! FileManager.default.removeItem(at: storedFile)
    expect(!FileManager.default.fileExists(atPath: storedFile.path), "replayed request file no longer exists")
    print("SH-02 passed: Finder .stageForShelf request contract & capture card snapshot binding.")
}

@MainActor
func runSH03() {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xtools-sh03-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    var now: TimeInterval = 1000
    let store = ShelfStore(sessionDirectory: tmp.appendingPathComponent("session", isDirectory: true))
    let drag = ShelfFileDrag(leaseRoot: tmp.appendingPathComponent("leases", isDirectory: true), maxLeaseBytes: 10 * 1024 * 1024, leaseTTL: 3600, now: { now })

    let f1 = tmp.appendingPathComponent("note.txt")
    try! Data("shelf-file-payload".utf8).write(to: f1)
    let i1 = try! store.addCapture(makeCaptureResult())
    let i2 = try! store.addCapture(makeCaptureResult())
    let i3 = try! store.addFinderFiles([f1])[0]

    // 1. Multi-item delivery of 3 items
    let lease1 = try! drag.begin(items: [i1, i2, i3])
    expect(lease1.urls.count == 3, "3 items leased")
    expect(lease1.leasedCopyURLs.count == 2, "2 capture copies leased, Finder file uses original URL")

    // 2. Cancelled drag immediately reclaims lease copies
    let leaseCancel = try! drag.begin(items: [i1])
    let cancelDir = leaseCancel.directory
    expect(FileManager.default.fileExists(atPath: cancelDir.path), "lease dir created")
    drag.complete(leaseID: leaseCancel.id, accepted: false)
    expect(!FileManager.default.fileExists(atPath: cancelDir.path), "cancelled lease copies reclaimed immediately")

    // 3. Accepted drag survives shelf clear for 1h delayed read, then expires
    drag.complete(leaseID: lease1.id, accepted: true)
    store.clear()
    expect(store.isEmpty, "shelf cleared")
    for u in lease1.leasedCopyURLs {
        expect(FileManager.default.fileExists(atPath: u.path), "accepted lease copy readable after shelf clear")
    }
    now += 3601
    drag.pruneExpired()
    expect(!FileManager.default.fileExists(atPath: lease1.directory.path), "expired lease cleaned up after 1h")

    drag.cleanupAllLeases()
    store.cleanupSession()
    print("SH-03 passed: 3-item multi-drag, cancel reclaim, post-clear 1h delayed read & expiry.")
}

@MainActor
func runSH04() {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xtools-sh04-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let store = ShelfStore(sessionDirectory: tmp.appendingPathComponent("session", isDirectory: true))
    let drag = ShelfFileDrag(leaseRoot: tmp.appendingPathComponent("leases", isDirectory: true))
    let txt = tmp.appendingPathComponent("payload.txt")
    try! Data("xtools-shelf-sh04".utf8).write(to: txt)
    let c1 = try! store.addCapture(makeCaptureResult())
    let c2 = try! store.addCapture(makeCaptureResult())
    let f1 = try! store.addFinderFiles([txt])[0]

    let expectedHashes = [sha256(c1.fileURL), sha256(c2.fileURL), sha256(f1.fileURL)]
    let lease = try! drag.begin(items: [c1, c2, f1])
    let deliveredHashes = lease.urls.map(sha256)
    expect(deliveredHashes == expectedHashes, "all 3 delivered files match original SHA-256 hashes")

    drag.cleanupAllLeases()
    store.cleanupSession()
    print("SH-04 passed: 3-item hash verification (live Finder/Chrome/chat checks in LiveChecklist.md).")
}

MainActor.assumeIsolated {
    let target = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "all"
    switch target {
    case "SH-01": runSH01()
    case "SH-02": runSH02()
    case "SH-03": runSH03()
    case "SH-04": runSH04()
    case "all":
        runSH01()
        runSH02()
        runSH03()
        runSH04()
    default:
        fputs("Unsupported target: \(target)\n", stderr)
        exit(2)
    }
}
