import AppKit
import SwiftUI

// Keep normal AppKit responder semantics inside the fixture without activating its process.
private final class PracticeWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override func addChildWindow(_ child: NSWindow, ordered place: NSWindow.OrderingMode) {
        child.alphaValue = 0
        child.ignoresMouseEvents = true
        super.addChildWindow(child, ordered: place)
    }
}

private func practiceFailure(_ reason: String) -> Never {
    FileHandle.standardError.write(Data(("FAIL: " + reason + "\n").utf8))
    exit(1)
}

private func descendants(of view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(descendants)
}

private func editors(in root: NSView) -> (source: NSTextView, destination: NSTextView) {
    root.layoutSubtreeIfNeeded()
    let views = descendants(of: root).compactMap { $0 as? NSTextView }
    guard let source = views.first(where: { $0.identifier?.rawValue == "selection.practice.source" }),
          let destination = views.first(where: { $0.identifier?.rawValue == "selection.practice.destination" })
    else { practiceFailure("Missing native source or paste destination in selection settings") }
    return (source, destination)
}

private func activeButton(in window: NSWindow) -> NSButton? {
    for child in window.childWindows ?? [] where child.isVisible {
        guard let content = child.contentView else { continue }
        if let copy = descendants(of: content).compactMap({ $0 as? NSButton }).first(where: {
            $0.tag == SelectionAction.copy.rawValue && !$0.isHiddenOrHasHiddenAncestor
        }) { return copy }
    }
    return nil
}

private func click(_ button: NSButton) {
    guard let panel = button.window else { practiceFailure("The copy button has no window") }
    let local = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
    func event(_ kind: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(with: kind, location: local, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    NSApp.postEvent(event(.leftMouseUp), atStart: true)
    panel.sendEvent(event(.leftMouseDown))
}

private func settlePractice(_ seconds: TimeInterval = 0.06) {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
}

private func drag(_ range: NSRange, in source: NSTextView, window: NSWindow) {
    func event(_ type: NSEvent.EventType, at index: Int) -> NSEvent {
        let caret = source.firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil)
        let point = window.convertPoint(fromScreen: NSPoint(x: caret.minX + 0.25, y: caret.midY))
        return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                                  pressure: type == .leftMouseUp ? 0 : 1)!
    }
    NSApp.postEvent(event(.leftMouseUp, at: NSMaxRange(range)), atStart: true)
    NSApp.postEvent(event(.leftMouseDragged, at: NSMaxRange(range)), atStart: true)
    window.sendEvent(event(.leftMouseDown, at: range.location))
    settlePractice()
}

@MainActor private func testSelectionPractice() {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let screen = NSScreen.screens.first!.visibleFrame
    let window = PracticeWindow(contentRect: .init(x: screen.midX - 260, y: screen.midY - 150, width: 520, height: 300),
                                styleMask: [.borderless], backing: .buffered, defer: false)
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.isReleasedWhenClosed = false
    defer { window.close() }

    // Check that the production settings entry point mounts both editors. Do not select or copy here.
    let settings = NSHostingView(rootView: SelectionSettingsView())
    window.contentView = settings
    window.orderBack(nil)
    settlePractice()
    _ = editors(in: settings)

    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    guard board.setString("previous fixture value", forType: .string) else { practiceFailure("The named test board is unavailable") }
    let practice = NSHostingView(rootView: SelectionPracticeView(board: board))
    window.contentView = practice
    settlePractice()
    let (source, destination) = editors(in: practice)
    guard source.isSelectable, destination.isEditable, destination.string.isEmpty,
          window.makeFirstResponder(source) else { practiceFailure("The practice editors are not ready") }

    let draggedText = "春风"
    let draggedRange = (source.string as NSString).range(of: draggedText)
    guard draggedRange.location != NSNotFound else { practiceFailure("Missing mouse selection sample") }
    let beforeDrag = board.changeCount
    drag(draggedRange, in: source, window: window)
    guard source.selectedRange() == draggedRange, board.changeCount == beforeDrag,
          let mouseCopy = activeButton(in: window) else { practiceFailure("Dragging did not offer Copy for the selected substring") }
    click(mouseCopy)
    guard board.string(forType: .string) == draggedText, destination.string.isEmpty else { practiceFailure("Mouse selection copy failed") }

    let sample = "湖面"
    let range = (source.string as NSString).range(of: sample)
    guard range.location != NSNotFound else { practiceFailure("The test substring is absent") }
    let initialGeneration = board.changeCount
    source.setSelectedRange(NSRange(location: range.location, length: 0))
    for _ in 0..<range.length { source.moveRightAndModifySelection(nil) }
    settlePractice()
    guard source.selectedRange() == range, board.changeCount == initialGeneration,
          let copy = activeButton(in: window) else { practiceFailure("A keyboard-selected substring did not offer Copy") }
    click(copy)
    guard board.string(forType: .string) == sample, destination.string.isEmpty,
          window.firstResponder === source else { practiceFailure("Copy must publish just the selection and preserve editor focus") }
    guard window.makeFirstResponder(destination), window.firstResponder === destination,
          destination.readSelection(from: board, type: .string), destination.string == sample
    else { practiceFailure("The actual destination editor could not paste the selected substring") }

    guard window.makeFirstResponder(source) else { practiceFailure("Cannot focus the source for a second selection") }
    source.setSelectedRange(NSRange(location: 0, length: 1))
    settlePractice()
    guard let previous = activeButton(in: window) else { practiceFailure("The second selection did not show the panel") }
    source.setSelectedRange(range)
    settlePractice()
    guard let replacement = activeButton(in: window), replacement !== previous else { practiceFailure("The floating panel did not follow the selection") }
    let generation = board.changeCount
    _ = previous.sendAction(previous.action, to: previous.target)
    guard board.changeCount == generation else { practiceFailure("A retired Copy button published the replacement selection") }
    source.setSelectedRange(NSRange(location: range.location, length: 0))
    settlePractice()
    guard activeButton(in: window) == nil else { practiceFailure("A collapsed selection left the button visible") }
    _ = replacement.sendAction(replacement.action, to: replacement.target)
    guard board.changeCount == generation else { practiceFailure("A collapsed selection wrote to the pasteboard") }

    source.setSelectedRange(range)
    settlePractice()
    guard let closingButton = activeButton(in: window) else { practiceFailure("Cannot verify page dismissal without a live panel") }
    window.contentView = NSView()
    settlePractice()
    _ = closingButton.sendAction(closingButton.action, to: closingButton.target)
    guard activeButton(in: window) == nil, board.changeCount == generation else { practiceFailure("Removing the practice page left a live Copy action") }
    print("Settings entry, mouse and keyboard substring selection, real panel clicks, native paste, stale controls and dismissal passed on a named pasteboard.")
}

MainActor.assumeIsolated { testSelectionPractice() }
