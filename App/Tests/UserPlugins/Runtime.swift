import AppKit
import Foundation
import WebKit

@MainActor enum PluginRuntimeTests {
    static func requireEventually(_ why: String, _ check: @escaping @MainActor () async -> Bool) async throws {
        for _ in 0..<120 {
            if await check() { return }
            try await Task.sleep(for: .milliseconds(80))
        }
        throw PluginFailure("测试超时 · " + why)
    }

    static func run(home: URL) async throws {
        let paths = PluginPaths(root: home.appending(path: "Library/Application Support/XTools"))
        let library = PluginLibrary(paths: paths, center: FakeNotifications())
        library.start()
        defer { library.stop() }
        try await requireEventually("初次加载") {
            FileManager.default.fileExists(atPath: paths.state.appending(path: "catalog.json").path)
        }
        precondition(library.items.isEmpty)
        let sdk = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appending(path: "docs/plugins/v1")
        func command(_ args: [String]) async throws -> [String: Any] {
            try await Task.detached {
                let process = Process()
                let out = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                process.arguments = ["-I", "-B", sdk.appending(path: "xtplugin.py").path] + args
                process.environment = ProcessInfo.processInfo.environment.merging(["HOME": home.path]) { _, v in v }
                process.standardOutput = out
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { throw PluginFailure("命令行工具失败") }
                return try JSONSerialization.jsonObject(with: out.fileHandleForReading.readDataToEndOfFile()) as! [String: Any]
            }.value
        }
        for sample in ["palette", "class-bell"] {
            let result = try await command([
                "pack", sdk.appending(path: "examples/" + sample).path,
                "--output-dir", home.appending(path: "成品").path, "--install", "--wait", "5",
            ])
            precondition(result["status"] as? String == "registered", "必须收到运行实例回执")
        }
        precondition(library.items.count == 2)
        try await WebTests.run(library, home: home)
        let tempSource = home.appending(path: "需求测试 ' 目录")
        try FileManager.default.createDirectory(at: tempSource, withIntermediateDirectories: true)
        let staging = tempSource.appending(path: "src-e2e")
        try FileManager.default.copyItem(at: sdk.appending(path: "examples/palette"), to: staging)
        let localKit = home.appending(path: "PluginKit")
        try FileManager.default.copyItem(at: sdk, to: localKit)
        let prompt = PluginPrompt(kit: localKit, output: tempSource, workspace: "src-e2e")
        let generated = prompt.render("做一个可记住选项的配色工具。")
        guard
            let commandLine = generated.split(separator: "\n").first(where: {
                $0.hasPrefix("/usr/bin/python3 ") && $0.contains(" --install")
            })
        else {
            throw PluginFailure("提示词缺少可执行命令")
        }
        let base = String(commandLine)
        for suffix in ["one", "two"] {
            let json = """
                {"id":"test.\(suffix)","name":"测试插件","version":"1.0.0","schemaVersion":1,"apiVersion":1,
                 "entry":"index.html","sidebar":{"icon":"pencil"},"capabilities":["storage.local"]}
                """
            try Data(json.utf8).write(to: staging.appending(path: "manifest.json"), options: .atomic)
            let result = try await Task.detached {
                let task = Process()
                let output = Pipe()
                task.executableURL = URL(fileURLWithPath: "/bin/sh")
                task.arguments = ["-c", base]
                task.environment = ProcessInfo.processInfo.environment.merging(["HOME": home.path]) { _, v in v }
                task.standardOutput = output
                try task.run()
                task.waitUntilExit()
                guard task.terminationStatus == 0 else { throw PluginFailure("提示词命令执行失败") }
                let report =
                    try JSONSerialization.jsonObject(with: output.fileHandleForReading.readDataToEndOfFile()) as! [String: Any]
                return report["status"] as? String
            }.value
            precondition(result == "registered")
            precondition(FileManager.default.fileExists(atPath: tempSource.appending(path: "test.\(suffix)-1.0.0.xtplugin").path))
        }
        let newest = library.enabled.first { $0.id == "test.two" }!
        let firstInstalled = library.enabled.first { $0.id == "example.palette" }!
        precondition(library.sidebarItems(active: nil).count == 3)
        precondition(library.sidebarItems(active: nil).first == newest)
        precondition(!library.sidebarItems(active: nil).contains(firstInstalled))
        precondition(library.sidebarItems(active: firstInstalled).contains(firstInstalled))
        precondition(library.search("palette") == [firstInstalled])
        precondition(library.search("  上课 ").map(\.id) == ["example.class-bell"])
        precondition(library.search("没有这个插件").isEmpty)
        try library.togglePin(firstInstalled)
        precondition(library.sidebarItems(active: nil).first == firstInstalled)
        try library.togglePin(newest)
        precondition(library.sidebarItems(active: nil).first == newest)
        do {
            try library.togglePin(library.enabled.first { $0.id == "test.one" }!)
            preconditionFailure("置顶不应占掉最后一个新插件位置")
        } catch {}
        let restored = PluginLibrary(paths: paths, center: FakeNotifications())
        precondition(restored.pinned == [newest.id, firstInstalled.id])
        try await WebTests.storage(library)
        for item in library.enabled where item.id.hasPrefix("test.") { try library.uninstall(item) }
        precondition(library.enabled.count == 2 && library.pinned == [firstInstalled.id])
        print("PASS · capped sidebar, pinned order, persistence, search, cleanup")
        print("PASS · generated prompt command, custom destination, storage isolation")
        let item = library.items.first(where: { $0.id == "example.palette" })!
        let bell = library.items.first(where: { $0.id == "example.class-bell" })!
        let lock = try paths.lockInstallation()
        do {
            try library.uninstall(item)
            preconditionFailure("安装时不可并发卸载")
        } catch {}
        precondition(library.enabled.contains(item))
        try lock.close()
        try library.setEnabled(false, item: item)
        try await requireEventually("停用") { !library.enabled.contains(item) }
        let disabled = try await command(["status", item.id])
        precondition(disabled["status"] as? String == "disabled")
        try library.setEnabled(true, item: library.items.first { $0.id == item.id }!)
        try await requireEventually("重新启用") { library.enabled.contains(item) }
        precondition(library.enabled.contains(bell))
        let original = try Data(contentsOf: paths.record(item.id))
        try Data("broken".utf8).write(to: paths.record(item.id), options: .atomic)
        try await requireEventually("损坏包不影响其他插件") {
            library.enabled == [bell] && library.issue != nil
        }
        try original.write(to: paths.record(item.id), options: .atomic)
        try await requireEventually("修复后自动重载") { library.enabled.count == 2 && library.issue == nil }
        try library.uninstall(item)
        try await requireEventually("卸载") { library.items == [bell] }
        precondition(!FileManager.default.fileExists(atPath: paths.record(item.id).path))
        precondition(FileManager.default.fileExists(atPath: home.appending(path: "成品/example.palette-1.0.0.xtplugin").path))
        try FileManager.default.moveItem(at: paths.plugins, to: home.appending(path: "MovedPlugins"))
        try await requireEventually("目录重建") {
            library.items.isEmpty && FileManager.default.fileExists(atPath: paths.plugins.path)
        }
        let again = try await command(["install", home.appending(path: "成品/example.palette-1.0.0.xtplugin").path, "--wait", "5"])
        precondition(again["status"] as? String == "registered")
        let imported = try await PluginImport.install(
            home.appending(path: "成品/example.class-bell-1.0.0.xtplugin"), kit: localKit, home: home)
        precondition(imported.id == "example.class-bell" && imported.status == "registered")
        try await requireEventually("本地包导入成功") { library.items.count == 2 }
        let invalid = home.appending(path: "invalid.xtplugin")
        try Data("not a zip".utf8).write(to: invalid)
        do {
            _ = try await PluginImport.install(invalid, kit: localKit, home: home)
            preconditionFailure("不应安装无效包")
        } catch {}
        precondition(library.items.count == 2)
        print("PASS · native package import and invalid archive rejection")
        print("PASS · empty library, real CLI, receipt, hot reload, disable, re-enable, corrupt package, uninstall")
    }
}
