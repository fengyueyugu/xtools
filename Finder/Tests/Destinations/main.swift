import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("xtools-destination-" + UUID().uuidString, isDirectory: true)
try fm.createDirectory(at: root, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: root) }

func folder(_ name: String) throws -> URL {
    let url = root.appendingPathComponent(name, isDirectory: true)
    try fm.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}

let sources = try folder("sources")
let firstDestination = try folder("one")
let secondDestination = try folder("two")
// Upgrading from a version with a saved favorite must not expose it as a command or a transfer target.
precondition(FinderCommand(rawValue: "favorite") == nil)
precondition(FinderCommand.allCases.contains(.copyTo) && FinderCommand.allCases.contains(.moveTo))
let favorite = try folder("favorite")
UserDefaults.standard.register(defaults: ["finder.favoriteDirectory": favorite.path])
let model = FinderIntegration()
var panels = 0
var completions = 0
for copy in [true, false] {
    for destination: URL? in [nil, firstDestination, secondDestination] {
        let source = sources.appendingPathComponent("item-\(panels)")
        let contents = Data(source.lastPathComponent.utf8)
        try contents.write(to: source)
        let previous = panels
        try model.chooseAndTransfer([source], copy: copy) { panel in
            panels += 1
            precondition(panel.canChooseDirectories && !panel.canChooseFiles && panel.canCreateDirectories)
            precondition(panel.title == (copy ? "选择复制目标" : "选择移动目标"))
            precondition(panel.prompt == (copy ? "复制到这里" : "移动到这里"))
            guard panel.directoryURL?.resolvingSymlinksInPath().path == sources.resolvingSymlinksInPath().path else {
                fputs("The destination picker must start at the current Finder directory.\n", stderr)
                exit(1)
            }
            // A second menu event during this dialog must not open another picker or start a transfer.
            do {
                try model.chooseAndTransfer([source], copy: copy) { _ in fatalError("A duplicate picker was opened") }
            } catch { fatalError("Unexpected nested command error: \(error)") }
            return destination
        }
        precondition(panels == previous + 1)
        if let destination {
            let deadline = Date().addingTimeInterval(5)
            while model.activeID != nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            precondition(model.activeID == nil && model.receipts.first?.completedCount == 1)
            let actual = try Data(contentsOf: destination.appendingPathComponent(source.lastPathComponent))
            precondition(actual == contents && fm.fileExists(atPath: source.path) == copy)
            completions += 1
        } else {
            let untouched = try Data(contentsOf: source)
            precondition(model.activeID == nil && untouched == contents)
        }
        precondition(model.receipts.count == completions)
    }
}
let favoriteContents = try fm.contentsOfDirectory(atPath: favorite.path)
precondition(panels == 6 && completions == 4 && favoriteContents.isEmpty)
print("Six native Finder picker configurations passed: two cancellations, four distinct transfer requests, reentrant dialogs suppressed.")
