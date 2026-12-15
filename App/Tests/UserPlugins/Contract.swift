import AppKit

enum PluginContract {
    static func verify() throws {
        let text = "  早上 8 点弹出我的课表。\n第二行保留 '引号' 和 $(x)。  "
        let output = URL(fileURLWithPath: "/tmp/目录 'A' $TMPDIR")
        let kit = URL(fileURLWithPath: "/Applications/XTools.app/Contents/Resources/PluginKit")
        let gen = PluginPrompt(kit: kit, output: output, workspace: "src-1234abcd")
        precondition(gen.render("   \n").isEmpty)
        let prompt = gen.render(text)
        for field in [
            text, "https://github.com/fengyueyugu/xtools/", "README.md", "/examples/",
            "xtplugin.py", "--install", "--output-dir", "用户自定义", "registered", "src-1234abcd",
        ] {
            precondition(prompt.contains(field), "提示词缺少 \(field)")
        }
        precondition(!prompt.contains("killall"))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        precondition(gen.copy(text, to: board))
        precondition(board.string(forType: .string) == prompt)
        precondition(!gen.copy("  ", to: board))
        precondition(board.string(forType: .string) == prompt)
        let longText = String(repeating: "每周一到五 08:00 提醒上课，08:45 提醒下课。\n", count: 500) + "最后一行。"
        precondition(gen.copy(longText, to: board))
        precondition(board.string(forType: .string) == gen.render(longText))
        precondition(gen.render(longText).contains(longText))
        let proc = Process()
        let pipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "printf %s " + PluginPrompt.quotedPath(output)]
        proc.standardOutput = pipe
        try proc.run()
        proc.waitUntilExit()
        precondition(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == output.path)
        let manifest = """
            {"schemaVersion":1,"apiVersion":1,"id":"user.demo","name":"课表","version":"1.0.0",
             "entry":"index.html","sidebar":{"icon":"bell"},"capabilities":["storage.local"]}
            """
        func verify(_ json: String, extras: [String: String] = [:]) -> Bool {
            let object: [String: Any] = [
                "manifest": try! JSONSerialization.jsonObject(with: Data(json.utf8)),
                "files": ["index.html": "dGVzdA=="].merging(extras, uniquingKeysWith: { _, new in new }),
            ]
            let data = try! JSONSerialization.data(withJSONObject: object)
            return (try? PluginPackage.decode(data, id: "user.demo")) != nil
        }
        precondition(verify(manifest))
        for changes in [
            ("user.demo", "x.demo"), ("user.demo", "../demo"), ("storage.local", "shell"),
            ("1.0.0", "1.0"), ("index.html", "../index.html"), ("课表", "\u{202E}课表"),
        ] {
            precondition(!verify(manifest.replacingOccurrences(of: changes.0, with: changes.1)))
        }
        for path in ["../link.js", "bad\\name.css", "a//f.js", "INDEX.html", "a.html", ".env", "foo.bin"] {
            precondition(!verify(manifest, extras: [path: "dGVzdA=="]), path)
        }
        print("PASS · prompt fidelity, quoting, host manifest/asset validation")
    }
}
