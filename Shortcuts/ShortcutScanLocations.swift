import AppKit
import SwiftUI

enum ShortcutScanLocations {
    static let key = "shortcuts.extraSearchPaths"
    static var paths: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func additionalApps() -> [URL] {
        additionalApps(at: paths.map { URL(fileURLWithPath: $0) })
    }

    static func additionalApps(at roots: [URL]) -> [URL] {
        let fm = FileManager.default
        var found = Set<URL>()
        for selected in roots {
            if Task.isCancelled { break }
            let root = selected.resolvingSymlinksInPath().standardizedFileURL
            guard fm.fileExists(atPath: root.path) else { continue }
            if root.pathExtension.lowercased() == "app" { found.insert(root); continue }
            guard let iterator = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                               options: [.skipsPackageDescendants, .skipsHiddenFiles]) else { continue }
            for case let url as URL in iterator {
                if Task.isCancelled { break }
                if url.pathExtension.lowercased() == "app" {
                    found.insert(url.standardizedFileURL)
                    iterator.skipDescendants()
                } else if iterator.level >= 4 { iterator.skipDescendants() }
            }
        }
        return found.sorted { $0.path < $1.path }
    }
}

struct ShortcutLocationsView: View {
    let onChange: () -> Void
    @State private var locations = ShortcutScanLocations.paths

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("附加扫描位置").font(.headline)
            Text("可选择应用或目录。目录读取四层，并补充 Spotlight 未收录的位置。")
                .font(.callout).foregroundStyle(.secondary)
            if !locations.isEmpty {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(locations, id: \.self) { path in
                            HStack {
                                Image(systemName: "folder").foregroundStyle(.secondary)
                                Text(path).lineLimit(1).truncationMode(.middle).help(path)
                                Spacer()
                                Button {
                                    locations.removeAll { $0 == path }; save()
                                } label: { Image(systemName: "minus.circle") }
                                    .buttonStyle(.plain).accessibilityLabel("移除扫描位置 " + path)
                            }
                        }
                    }
                }.frame(maxHeight: min(160, CGFloat(locations.count * 28)))
            }
            Button("添加应用或目录…") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = true
                panel.allowedContentTypes = [.applicationBundle, .folder]
                panel.canChooseDirectories = true
                panel.allowsMultipleSelection = true
                panel.treatsFilePackagesAsDirectories = false
                guard panel.runModal() == .OK else { return }
                let new = Set(locations + panel.urls.map { $0.standardizedFileURL.path }).sorted()
                guard new != locations else { return }
                locations = new; save()
            }
        }.padding(16).frame(width: 365, alignment: .leading)
    }

    private func save() {
        UserDefaults.standard.set(locations, forKey: ShortcutScanLocations.key)
        onChange()
    }
}
