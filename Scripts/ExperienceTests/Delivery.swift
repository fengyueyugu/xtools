import AppKit
import Foundation

extension ExperienceTests {
    static func presentationAndPair() async throws {
        let store = ShelfStore(maxItems: 2)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally(); store.cleanupSession() }
        let image = try masked(sample())
        let expected = try CaptureRaster.encode(image.image, format: "png")
        let request = OCRRequest(source: .result(image.id), generation: 4)
        let lines = [CaptureTextLine(text: "已校对", boundingBox: .zero, confidence: 1)]
        let preview = CaptureOCRPreview(pasteboardProvider: { pasteboard }, currentGenerationProvider: { 4 })
        preview.onStage = { try await store.stage($0, text: $1) }
        let originalCount = pasteboard.changeCount
        preview.presentLoading(request: request)
        preview.attach(image)
        preview.present(request: request, lines: lines)
        preview.exportPair(stage: true)
        for _ in 0..<100 where preview.isOpen { try await Task.sleep(for: .milliseconds(10)) }
        check(!preview.isOpen && store.items.count == 2 && pasteboard.changeCount == originalCount, "校对后可直接入架，保持剪贴板")
        let staged = store.validatedItems()
        guard staged.count == 2 else { return }
        check(try Data(contentsOf: staged[0].fileURL) == expected, "图文入架匹配已遮盖像素")
        check(try String(contentsOf: staged[1].fileURL, encoding: .utf8) == "已校对", "图文入架文字一致")
        let thumb = await ShelfThumbnailCache.thumbnail(for: staged[0])
        let hit = await ShelfThumbnailCache.thumbnail(for: staged[0])
        check(thumb != nil && thumb === hit, "同一版本只解码一次")
        let icon = await ShelfThumbnailCache.thumbnail(for: staged[1])
        check(icon == nil, "文字不走图片解码")
        ShelfThumbnailCache.clear()
        check(ShelfThumbnailCache.cached(staged[0]) == nil, "关闭面板时可释放缓存")

        let copy = CaptureOCRPreview(pasteboardProvider: { pasteboard }, currentGenerationProvider: { 4 })
        copy.presentLoading(request: request)
        copy.attach(image)
        copy.present(request: request, lines: lines)
        copy.exportPair(stage: false)
        for _ in 0..<100 where copy.isOpen { try await Task.sleep(for: .milliseconds(10)) }
        check(!copy.isOpen && pasteboard.string(forType: .string) == "已校对", "图文复制同时交付文字")
        check(pasteboard.data(forType: .png) == expected && pasteboard.data(forType: .tiff) != nil, "图文复制同时交付图片")

        let blocked = CaptureOCRPreview(pasteboardProvider: { pasteboard }, currentGenerationProvider: { 4 })
        blocked.onStage = { _, _ in throw ShelfError.itemLimitExceeded(maxItems: 2) }
        blocked.presentLoading(request: request)
        blocked.attach(image)
        blocked.present(request: request, lines: lines)
        blocked.exportPair(stage: true)
        try await Task.sleep(for: .milliseconds(50))
        check(blocked.isOpen && blocked.confirmCopy(), "入架失败保留可重试的校对文字")
        let expiry = ShelfFileDrag(leaseTTL: 0.08)
        defer { expiry.cleanupAllLeases() }
        let lease = try expiry.begin(items: staged)
        expiry.complete(leaseID: lease.id, accepted: true)
        try await Task.sleep(for: .milliseconds(500))
        check(!FileManager.default.fileExists(atPath: lease.directory.path), "无后续操作也能清理过期副本")
    }

    static func scrollingUndo() throws {
        func raster(_ offset: Int) throws -> CGImage {
            let context = try CaptureRaster.context(width: 152, height: 160)
            for row in 0..<160 {
                let pos = row + offset
                context.setFillColor(CGColor(gray: CGFloat((pos * pos + 13 * pos) % 197 + 38) / 255, alpha: 1))
                context.fill(CGRect(x: 0, y: 159 - row, width: 152, height: 1))
            }
            return context.makeImage()!
        }
        var capture = try VerticalCapture(raster(0))
        check(try capture.append(raster(54)) == .added(54) && capture.overlap == 106, "重叠与剩余长度")
        let output = try CaptureRaster.encode(capture.image(), format: "png")
        capture.undoLast()
        check(capture.count == 1 && capture.height == 160 && capture.overlap == nil, "撤销到一段")
        check(try capture.append(raster(54)) == .added(54), "撤销恢复上次匹配指纹")
        check(try CaptureRaster.encode(capture.image(), format: "png") == output, "重做像素一致")
    }
}
