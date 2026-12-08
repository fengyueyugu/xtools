import AppKit
import Darwin
import Foundation

func rejects(_ body: () throws -> Void) {
    do { try body(); fatalError("Expected operation to fail") } catch {}
}

let fm = FileManager.default
let base = fm.temporaryDirectory.appendingPathComponent("xtools-finder-test-" + UUID().uuidString, isDirectory: true)
try fm.createDirectory(at: base, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: base) }
let folder = base.appendingPathComponent("target", isDirectory: true)
try fm.createDirectory(at: folder, withIntermediateDirectories: false)
let note = try FinderActions.createDocument(.newMarkdown, in: folder)
try Data("保留旧笔记".utf8).write(to: note)
let nextNote = try FinderActions.createDocument(.newMarkdown, in: folder)
let preserved = try String(contentsOf: note, encoding: .utf8)
precondition(note != nextNote && note.pathExtension == "md" && preserved == "保留旧笔记")
let textDoc = try FinderActions.createDocument(.newText, in: folder)
precondition(textDoc.pathExtension == "txt")
let richDoc = try FinderActions.createDocument(.newRTF, in: folder)
let richData = try Data(contentsOf: richDoc)
precondition(NSAttributedString(rtf: richData, documentAttributes: nil) != nil)
let source = base.appendingPathComponent("带 空格'$(touch SHOULD_NOT_EXIST).txt")
try Data("source".utf8).write(to: source)
let board = NSPasteboard.withUniqueName()
defer { board.releaseGlobally() }
try FinderActions.copyPaths([source, folder], to: board)
precondition(board.string(forType: .string) == source.path + "\n" + folder.path)
let copyFolder = base.appendingPathComponent("copies")
try fm.createDirectory(at: copyFolder, withIntermediateDirectories: false)
let copySource = try CutFile(source)
try FinderActions.copy(copySource, to: copyFolder)
rejects { try FinderActions.copy(copySource, to: copyFolder) }
let copiedContents = try Data(contentsOf: copyFolder.appendingPathComponent(source.lastPathComponent))
let copiedNames = try fm.contentsOfDirectory(atPath: copyFolder.path)
precondition(copiedNames.count == 1 && copiedContents == Data("source".utf8))
let chosen = try FinderActions.prepareCut([source], board: board)
precondition(FileManager.default.fileExists(atPath: source.path))
precondition((board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly:true]) as? [URL])?.first?.path == source.path)
try FinderActions.preflight(chosen, to: folder)
let destination = folder.appendingPathComponent(source.lastPathComponent)
try Data("existing".utf8).write(to: destination)
rejects { try FinderActions.move(chosen[0], to: folder) }
let original = try Data(contentsOf: source)
let existing = try Data(contentsOf: destination)
precondition(original == Data("source".utf8) && existing == Data("existing".utf8))
try fm.removeItem(at: destination)
try fm.createSymbolicLink(atPath: destination.path, withDestinationPath: "/nowhere/missing")
rejects { try FinderActions.preflight(chosen, to: folder) }
try fm.removeItem(at: destination)
try FinderActions.move(chosen[0], to: folder)
precondition(!fm.fileExists(atPath: source.path) && fm.fileExists(atPath: destination.path))
rejects { try FinderActions.preflight([CutFile(folder)], to: folder) }
let sibling = base.appendingPathComponent("sibling")
try fm.createDirectory(at: sibling, withIntermediateDirectories: false)
let a = base.appendingPathComponent("repeat")
let b = sibling.appendingPathComponent("repeat")
try Data().write(to: a)
try Data().write(to: b)
rejects { try FinderActions.preflight([CutFile(a), CutFile(b)], to: folder) }
let replaced = try CutFile(a)
try fm.moveItem(at: a, to: base.appendingPathComponent("original"))
try Data("replacement".utf8).write(to: a)
rejects { try FinderActions.move(replaced, to: folder) }
let symlink = base.appendingPathComponent("alias")
try fm.createSymbolicLink(at: symlink, withDestinationURL: destination)
try FinderActions.move(CutFile(symlink), to: folder)
let linkTarget = try fm.destinationOfSymbolicLink(atPath: folder.appendingPathComponent("alias").path)
precondition(linkTarget == destination.path)
let requestDir = base.appendingPathComponent("requests")
let request = FinderRequest(command: .paste, urls: [folder])
let link = try request.store(in: requestDir)
let parsed = try FinderRequest.take(link, in: requestDir)
precondition(parsed?.command == .paste && parsed?.urls.first?.path == folder.path)
let replay = try FinderRequest.take(link, in: requestDir)
precondition(replay == nil)
let injected = try FinderRequest.take(URL(string: "xtools-finder://request/" + UUID().uuidString + "?action=paste&to=/tmp")!, in: requestDir)
precondition(injected == nil)
let linkedRequest = try request.store(in: requestDir)
let requestFile = requestDir.appendingPathComponent(linkedRequest.lastPathComponent + ".json")
try fm.removeItem(at: requestFile)
try fm.createSymbolicLink(at: requestFile, withDestinationURL: a)
rejects { _ = try FinderRequest.take(linkedRequest, in: requestDir) }
if CommandLine.arguments.count == 2 {
    let otherVolume = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let otherDest = otherVolume.appendingPathComponent(b.lastPathComponent)
    precondition(tryDevice(otherVolume) != tryDevice(b))
    try Data("existing".utf8).write(to: otherDest)
    rejects { try FinderActions.move(CutFile(b), to: otherVolume) }
    let data = try Data(contentsOf: otherDest)
    precondition(data == Data("existing".utf8) && fm.fileExists(atPath: b.path))
    try fm.removeItem(at: otherDest)
    try FinderActions.move(CutFile(b), to: otherVolume)
    precondition(fm.fileExists(atPath: otherDest.path) && !fm.fileExists(atPath: b.path))
    try fm.removeItem(at: otherDest)
    print("Cross-volume move and collision preservation passed")
}
print("Finder copy/cut, move preflight, atomic no-overwrite, symlink, changed source and single-use request checks passed")

func tryDevice(_ url: URL) -> dev_t {
    var info = stat()
    precondition(stat(url.path, &info) == 0)
    return info.st_dev
}
