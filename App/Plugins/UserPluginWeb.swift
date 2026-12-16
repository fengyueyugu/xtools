import AppKit
import WebKit

/// Bind identity to a particular web view, never to a caller-provided ID. A fresh instance owns each visit.
@MainActor
final class PluginWebSession: NSObject, WKURLSchemeHandler, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply {
    private let item: PluginListing
    private let library: PluginLibrary
    private let origin = "xtplugin://" + UUID().uuidString.lowercased()
    private var entry: URL { URL(string: origin + "/index.html")! }
    private var resources: [String: Data] = [:]
    private weak var view: WKWebView?
    private var valid = true
    private var confirming = false
    private var pickingSound = false
    private var lastBurst = Date.distantPast
    private var calls = 0
    var onError: ((String) -> Void)?
    var isActive: Bool { valid && library.enabled.contains(item) }

    init(item: PluginListing, library: PluginLibrary) {
        self.item = item
        self.library = library
    }

    func makeView() async throws -> WKWebView {
        let package = try await Task.detached(priority: .userInitiated) { [paths = library.paths, item] in
            try paths.load(item.id, expectedDigest: item.digest).0
        }.value
        let blocked = ["http", "https", "ws", "wss", "ftp", "file"].map {
            ["trigger": ["url-filter": "^" + $0 + ":"], "action": ["type": "block"]]
        }
        let policy = String(decoding: try JSONEncoder().encode(blocked), as: UTF8.self)
        let rules = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "xtools.private-plugins.v1", encodedContentRuleList: policy)
        guard let rules, isActive, !Task.isCancelled, view == nil else { throw PluginFailure("插件已关闭或加载规则不可用。") }
        resources = package.files
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.setURLSchemeHandler(self, forURLScheme: "xtplugin")
        config.userContentController.add(rules)
        if !item.manifest.capabilities.isEmpty {
            config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "xtools")
        }
        let web = WKWebView(frame: .zero, configuration: config)
        view = web
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsLinkPreview = false
        web.load(URLRequest(url: entry))
        return web
    }

    func invalidate() {
        valid = false
        onError = nil
        library.reminders.scheduler.stop(pluginID: item.id, previewOnly: true)
        resources.removeAll()
        view?.configuration.userContentController.removeScriptMessageHandler(forName: "xtools", contentWorld: .page)
        view?.navigationDelegate = nil
        view?.uiDelegate = nil
        view?.stopLoading()
        view = nil
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard isActive, view === webView, let url = task.request.url, url.host == entry.host,
            task.request.httpMethod == "GET", url.scheme == "xtplugin",
            let mime = PluginPackage.types[url.pathExtension]
        else {
            task.didFailWithError(URLError(.noPermissionsToReadFile))
            return
        }
        let key = String(url.path.dropFirst())
        guard url.absoluteString == origin + "/" + key, let bytes = resources[key] else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let policy =
            "default-src 'none'; script-src xtplugin:; style-src xtplugin: 'unsafe-inline'; "
            + "img-src xtplugin:; font-src xtplugin:; connect-src 'none'; worker-src 'none'; "
            + "object-src 'none'; base-uri 'none'; form-action 'none'; frame-src 'none'"
        let headers = [
            "Content-Type": mime + (mime.hasPrefix("text/") ? "; charset=utf-8" : ""),
            "Content-Security-Policy": policy, "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer",
        ]
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        task.didReceive(response)
        task.didReceive(bytes)
        task.didFinish()
    }

    // Resources above are served synchronously from the immutable package snapshot.
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        let permitted =
            isActive && view === webView && action.request.url == entry && action.targetFrame?.isMainFrame == true
            && !action.shouldPerformDownload
        decisionHandler(permitted ? .allow : .cancel)
    }
    func webView(
        _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void
    ) { completionHandler(nil) }
    func webView(
        _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) { decisionHandler(.deny) }
    #if XTOOLS_SDK_MACOS_27 || (!XTOOLS_SDK_EXPLICIT && compiler(>=6.4))
    @available(macOS 27.0, *)
    func webView(
        _ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo, decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.deny)
    }
    #endif
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if isActive { onError?("插件页面停止响应，可重新加载。") }
        invalidate()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if isActive && (error as? URLError)?.code != .cancelled { onError?("插件入口无法加载。请检查资源文件。") }
    }

    private func storage(_ method: String, params: [String: Any]) throws -> Any {
        guard item.manifest.capabilities.contains("storage.local"),
            let key = params["key"] as? String, PluginManifest.matches(key, "[a-zA-Z0-9._-]{1,64}")
        else {
            throw PluginFailure("未声明存储能力或键名无效。")
        }
        let file = library.paths.stateFile(item.id, "storage")
        var entries: [String: String] = [:]
        if FileManager.default.fileExists(atPath: file.path) {
            entries = try JSONDecoder().decode([String: String].self, from: PluginPaths.read(file, limit: 262144))
        }
        switch method {
        case "storage.get" where params.count == 1: return entries[key] as Any? ?? NSNull()
        case "storage.set" where params.count == 2:
            guard let value = params["value"] as? String else { throw PluginFailure("需要字符串值。") }
            entries[key] = value
        case "storage.remove" where params.count == 1: entries.removeValue(forKey: key)
        default: throw PluginFailure("存储操作无效。")
        }
        let data = try JSONEncoder().encode(entries)
        guard data.count <= 262144 else { throw PluginFailure("插件存储已满。") }
        try data.write(to: file, options: .atomic)
        return true
    }

    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage,
        replyHandler reply: @escaping (Any?, String?) -> Void
    ) {
        guard isActive, let web = view, message.webView === web, web.url == entry,
            message.frameInfo.isMainFrame, message.frameInfo.request.url == entry
        else {
            reply(nil, "插件会话已失效。")
            return
        }
        if Date().timeIntervalSince(lastBurst) >= 1 {
            calls = 0
            lastBurst = Date()
        }
        calls += 1
        guard calls <= 40, let body = message.body as? [String: Any], body.count == 3,
            let version = body["v"] as? NSNumber, CFGetTypeID(version) != CFBooleanGetTypeID(), version == 1,
            let method = body["method"] as? String, let params = body["params"] as? [String: Any],
            JSONSerialization.isValidJSONObject(body),
            let raw = try? JSONSerialization.data(withJSONObject: body), raw.count <= 16384
        else {
            reply(nil, "调用格式、频率或消息大小超限。")
            return
        }
        do {
            if method.hasPrefix("storage.") {
                reply(try storage(method, params: params), nil)
                return
            }
            guard item.manifest.capabilities.contains("notifications.weekly") else { throw PluginFailure("插件未声明提醒能力。") }
            if method == "weekly.list", params.isEmpty {
                let data = try JSONEncoder().encode(library.reminders.list(item.id))
                reply(try JSONSerialization.jsonObject(with: data), nil)
                return
            }
            if method.hasPrefix("weekly.sound.") {
                try handleSound(method, params: params, web: web, reply: reply)
                return
            }
            guard method == "weekly.replace", Set(params.keys) == ["zone", "rules"], !confirming, !pickingSound,
                let zone = params["zone"] as? String, let rules = params["rules"] as? [[String: Any]],
                rules.allSatisfy({ rule in
                    let keys = Set(rule.keys)
                    guard keys.isSuperset(of: ["id", "days", "at", "title"]),
                        keys.isSubset(of: ["id", "days", "at", "title", "sound"])
                    else { return false }
                    if let sound = rule["sound"], !(sound is NSNull) {
                        guard let id = sound as? String, PluginSoundItem.validID(id) else { return false }
                    }
                    return true
                })
            else {
                throw PluginFailure("提醒请求无效或正在等待确认。")
            }
            let bytes = try JSONSerialization.data(withJSONObject: rules)
            let plan = PluginPlan(zone: zone, rules: try JSONDecoder().decode([PluginReminder].self, from: bytes))
            try plan.validate()
            let availableSounds = library.reminders.sounds.list(item.id)
            let soundNames = Dictionary(uniqueKeysWithValues: availableSounds.map { ($0.id, $0.name) })
            guard plan.customSoundRules.allSatisfy({ $0.sound.map({ soundNames[$0] != nil }) == true }) else {
                throw PluginFailure("所选铃声不存在或已被移除，请重新选择。")
            }
            guard let window = web.window, window.isVisible, window.isKeyWindow, window.attachedSheet == nil else {
                throw PluginFailure("请回到插件窗口再设置提醒。")
            }
            confirming = true
            let alert = NSAlert()
            alert.messageText = "允许「\(item.manifest.name)」更改每周提醒？"
            alert.informativeText = "\(item.id) · 将替换这个插件的原有计划。"
            let summaryText = plan.summary(soundNames: soundNames)
            if plan.rules.count <= 4 && !plan.hasCustomSound {
                alert.informativeText += "\n\n" + summaryText
            } else {
                let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 390, height: 175))
                let text = NSTextView(frame: scroll.bounds)
                text.isEditable = false
                text.isVerticallyResizable = true
                text.autoresizingMask = [.width]
                text.textContainer?.widthTracksTextView = true
                text.string = summaryText
                text.font = .systemFont(ofSize: 13)
                scroll.documentView = text
                scroll.hasVerticalScroller = true
                alert.accessoryView = scroll
            }
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "确认更改")
            alert.beginSheetModal(for: window) { [weak self] response in
                guard let self else {
                    reply(nil, "插件已关闭。")
                    return
                }
                Task { @MainActor in
                    defer { self.confirming = false }
                    do {
                        guard response == .alertSecondButtonReturn else { throw PluginFailure("已取消。") }
                        try await self.library.reminders.replace(
                            plan, for: self.item.id, name: self.item.manifest.name,
                            isCurrent: { self.isActive })
                        reply(["count": plan.count], nil)
                    } catch { reply(nil, error.localizedDescription) }
                }
            }
        } catch { reply(nil, error.localizedDescription) }
    }

    private func handleSound(
        _ method: String, params: [String: Any], web: WKWebView,
        reply: @escaping (Any?, String?) -> Void
    ) throws {
        switch method {
        case "weekly.sound.list":
            guard params.isEmpty else { throw PluginFailure("铃声列表请求参数无效。") }
            reply(library.reminders.sounds.list(item.id).map(\.payload), nil)
        case "weekly.sound.preview":
            guard Set(params.keys) == ["id"], let soundID = params["id"] as? String,
                PluginSoundItem.validID(soundID)
            else { throw PluginFailure("试听参数无效。") }
            try library.reminders.scheduler.preview(soundID: soundID, pluginID: item.id)
            reply(true, nil)
        case "weekly.sound.stop":
            guard params.isEmpty else { throw PluginFailure("停止试听参数无效。") }
            library.reminders.scheduler.stop(pluginID: item.id, previewOnly: false)
            reply(true, nil)
        case "weekly.sound.remove":
            guard Set(params.keys) == ["id"], let soundID = params["id"] as? String,
                PluginSoundItem.validID(soundID)
            else { throw PluginFailure("删除铃声参数无效。") }
            guard !library.reminders.isSoundInUse(soundID, for: item.id) else {
                throw PluginFailure("该铃声正用于已启用的提醒，请先更改或清除对应提醒。")
            }
            library.reminders.scheduler.stop(pluginID: item.id, previewOnly: false)
            try library.reminders.sounds.remove(soundID: soundID, for: item.id)
            reply(true, nil)
        case "weekly.sound.pick":
            guard params.isEmpty, !pickingSound, !confirming else {
                throw PluginFailure("铃声选择请求无效或已有弹窗正在处理。")
            }
            guard let window = web.window, window.isVisible, window.isKeyWindow, window.attachedSheet == nil else {
                throw PluginFailure("请回到插件窗口再选择音频。")
            }
            pickingSound = true
            let panel = NSOpenPanel()
            panel.title = "选择自定义铃声"
            panel.message = "为「\(item.manifest.name)」选择本地音频（MP3 / M4A / WAV / AIFF / CAF，≤ 10 MiB、≤ 10 分钟）。"
            panel.prompt = "使用此音频"
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.allowedContentTypes = PluginSoundItem.allowedContentTypes
            panel.beginSheetModal(for: window) { [weak self] response in
                guard let self else {
                    reply(nil, "插件已关闭。")
                    return
                }
                Task { @MainActor in
                    defer { self.pickingSound = false }
                    guard self.isActive else {
                        reply(nil, "插件会话已失效。")
                        return
                    }
                    guard response == .OK, let url = panel.url else {
                        reply(NSNull(), nil)
                        return
                    }
                    do {
                        let sound = try self.library.reminders.sounds.importFile(
                            from: url, for: self.item.id,
                            validator: { try self.library.reminders.scheduler.player.validate(fileAt: $0) })
                        reply(sound.payload, nil)
                    } catch { reply(nil, error.localizedDescription) }
                }
            }
        default:
            throw PluginFailure("不支持的铃声接口。")
        }
    }
}
