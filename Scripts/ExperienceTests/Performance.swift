import AppKit

extension ExperienceTests {
    static func measureShelf() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let base = try sample(3840, 2160)
        let png = try CaptureRaster.encode(base.image, format: "png")
        let store = ShelfStore()
        let drag = ShelfFileDrag()
        defer { store.cleanupSession(); drag.cleanupAllLeases(); ShelfThumbnailCache.clear() }
        let now = { ProcessInfo.processInfo.systemUptime * 1000 }
        for _ in 0..<20 {
            let result = CaptureResult(encodedPNG: png, image: base.image, mode: .area, format: "png", file: nil, displayID: nil)
            try await store.stage(result)
        }
        let six = Array(store.items.prefix(6))
        let start = now()
        let tasks = six.map { item in Task { await ShelfThumbnailCache.thumbnail(for: item) } }
        for job in tasks {
            let value = await job.value
            precondition(value != nil)
        }
        let cold = now() - start
        var selection: [Double] = [], single: [Double] = [], multi: [Double] = []
        for _ in 0..<50 {
            try autoreleasepool {
                let mark = now()
                for item in six { precondition(ShelfThumbnailCache.cached(item) != nil) }
                selection.append(now() - mark)
                for n in [1, 6] {
                    let begin = now()
                    let valid = store.validatedItems(ids: Array(six.prefix(n).map(\.id)))
                    precondition(valid.count == n)
                    let lease = try drag.begin(items: valid)
                    for (item, url) in zip(valid, lease.urls) {
                        let pb = NSPasteboardItem()
                        pb.setString(url.absoluteString, forType: .fileURL)
                        if n == 1 { CaptureTransfer.offer(url, on: pb) { true } }
                        let preview = ShelfThumbnailCache.dragImage(for: item)
                        let dragging = NSDraggingItem(pasteboardWriter: pb)
                        dragging.setDraggingFrame(CGRect(origin: .zero, size: preview.size), contents: preview)
                    }
                    let dt = now() - begin
                    if n == 1 { single.append(dt) } else { multi.append(dt) }
                    drag.complete(leaseID: lease.id, accepted: false)
                }
            }
        }
        print(String(format: "20 items / 6 x 4K async cold %.2f ms, 50 iterations p95 cached %.3f ms, single %.2f ms, six %.2f ms",
                     cold, selection.sorted()[47], single.sorted()[47], multi.sorted()[47]))
        guard single.sorted()[47] <= 50 && multi.sorted()[47] <= 50 else { exit(1) }
    }
}
