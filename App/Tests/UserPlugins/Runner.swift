import AppKit

@main struct UserPluginTests {
    @MainActor static func main() async {
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        do {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            try PluginContract.verify()
            try await ServiceTests.run(home)
            try await PluginRuntimeTests.run(home: home)
            print("PASS · XTools 用户插件")
        } catch {
            print("FAIL · \(error.localizedDescription)")
            exit(1)
        }
    }
}
