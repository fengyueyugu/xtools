import SwiftUI

struct FinderMenuSettingsView: View {
    @State private var disabled = FinderMenuPreferences.disabled
    @State private var message: String?
    private let columns = [GridItem(.adaptive(minimum: 155), spacing: 12)]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("勾选的操作直接显示在 Finder 右键菜单里。只保留常用类型，可以缩短菜单。")
                .font(.callout).foregroundStyle(.secondary)
            group("新建文件类型", commands: FinderCommand.allCases.filter { $0.template != nil })
            Divider()
            group("右键操作", commands: FinderCommand.allCases.filter { $0.template == nil })
            if let message { Text(message).foregroundStyle(.red).font(.caption) }
        }
    }

    private func group(_ title: String, commands: [FinderCommand]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.headline)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                ForEach(commands) { command in
                    Toggle(command.title, isOn: Binding(
                        get: { !disabled.contains(command.rawValue) },
                        set: { visible in
                            var updated = disabled
                            if visible { updated.remove(command.rawValue) }
                            else { updated.insert(command.rawValue) }
                            if FinderMenuPreferences.save(updated) {
                                disabled = updated
                                message = nil
                            } else { message = "菜单选项暂未保存，请重试。" }
                        }
                    )).toggleStyle(.checkbox)
                }
            }
        }
    }
}
