import AppKit

let target = NSObject()
func menu(_ background: Bool, _ hidden: Set<String> = []) -> [NSMenuItem] {
    XToolsFinderSync.commandMenu(background: background, hidden: hidden, receiver: target)?.items ?? []
}
for background in [false, true] {
    let items = menu(background)
    precondition(!items.isEmpty && items.allSatisfy { $0.submenu == nil })
    precondition(!items.first!.isSeparatorItem && !items.last!.isSeparatorItem)
    precondition(items.filter { !$0.isSeparatorItem }.allSatisfy { $0.target === target && $0.action != nil })
    precondition(items.contains { $0.title.hasPrefix("新建Markdown") && $0.action ==
        NSSelectorFromString(background ? "createMarkdownHere:" : "createMarkdown:") })
    precondition(items.contains { $0.title == FinderCommand.stageForShelf.title } == !background)
    let all = Set(FinderCommand.allCases.map(\.rawValue))
    precondition(menu(background, all).isEmpty)
    precondition(menu(background, all.subtracting(["copyPaths"])).map(\.title) == ["复制路径"])
}
print("Flat Finder menus, selectors, empty sections and container actions passed")
