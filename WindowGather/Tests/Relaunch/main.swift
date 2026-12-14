import Foundation

let editor = WindowAppIdentity.bundle("org.example.Editor")
let other = WindowAppIdentity.executable("Editor")
let location = WindowGatherLocation(displayID: "left", spaceID: 12)
let area = CGRect(x: 200, y: 70, width: 1200, height: 720)
func item(_ pid: pid_t, _ identity: WindowAppIdentity) -> GatheredAppItem {
    GatheredAppItem(pid: pid, name: "Editor", preferredTitle: "Document", windowID: UInt32(pid + 1), identity: identity)
}
var store = WindowGatherGroups()
var group = store.create(at: location, customFrame: area, mode: .tiled, layout: WindowGatherLayout())
group.replaceApps(with: [item(11, editor), item(12, other)])
group.layout.setDivider(vertical: true, fraction: 0.4, stageSize: area.size)
group.layout.assign(11, to: 1)
group.layout.assign(12, to: 0)
group.bringToFront(11)
store.submit(group)
store.applicationExited(11)
let partial = store.group(id: group.id)!
precondition(partial.apps == [item(12, other)] && partial.activePID == 12 && store.owner(of: 11) == nil)
precondition(store.destination(for: editor) == partial && store.destination(for: other) == nil)
precondition(partial.returning(item(13, .bundle("org.example.Other"))) == nil)
precondition(partial.returning(item(12, editor)) == nil)
let restored = partial.returning(item(21, editor))!
precondition(restored.apps == [item(21, editor), item(12, other)] && restored.waitingApps.isEmpty)
precondition(restored.activePID == partial.activePID, "a background launch must not change the current member")
precondition(restored.location == group.location && restored.customFrame == area)
precondition(restored.frame(for: 21, in: area) == group.frame(for: 11, in: area))
precondition(restored.layout.region(for: 12) == 0 && restored.layout.assignments[11] == nil)
precondition(store.group(id: group.id) == partial, "do not commit membership before verifying the move")

store.applicationExited(12)
let empty = store.group(id: group.id)!
precondition(empty.apps.isEmpty && empty.waitingApps.count == 2)
precondition(store.create(at: location, customFrame: nil, mode: .tiled, layout: .init()).number != group.number)
store.submit(empty.returning(item(22, other))!)
store.submit(store.destination(for: editor)!.returning(item(21, editor))!)
precondition(store.group(id: group.id)?.apps == [item(21, editor), item(22, other)])
precondition(store.destination(for: editor) == nil, "duplicate launch must be ignored")

var edited = store
edited.removeApp(21)
precondition(edited.destination(for: editor) == nil, "explicit removal is permanent")
edited.applicationExited(22)
edited.dissolve(group.id)
precondition(edited.destination(for: other) == nil && edited.groups.isEmpty)
edited = store
edited.applicationExited(21)
edited.dissolveAll()
precondition(edited.destination(for: editor) == nil)

var another = store.create(at: location, customFrame: nil, mode: .maximized, layout: .init())
another.replaceApps(with: [item(31, editor)])
var multiple = store
multiple.submit(another)
multiple.applicationExited(21)
precondition(multiple.destination(for: editor) == nil, "another instance is already grouped")
multiple.applicationExited(31)
precondition(multiple.destination(for: editor) == nil, "ambiguous groups must not take a new instance")
var explicit = multiple.group(id: another.id)!
explicit.replaceApps(with: [item(41, editor)])
multiple.submit(explicit)
precondition(multiple.group(id: another.id)?.waitingApps.isEmpty == true, "manual choice consumes that group's place")
precondition(multiple.group(id: group.id)?.waitingApps.count == 1)
multiple.applicationExited(41)
precondition(multiple.group(id: another.id)?.waitingApps.count == 1)
let waiting = multiple.group(id: another.id)!.waitingApps[0]
multiple.forget(waiting, in: another.id)
precondition(multiple.group(id: another.id) == nil && multiple.destination(for: editor)?.id == group.id)

// A second saved record on another desktop may already be waiting at
// startup. Only one of these records was actually associated before quit.
var withSavedCopy = store
var savedCopy = another
savedCopy.replaceMembers([.waiting(.init(identity: editor, name: "Editor", region: 0))])
try withSavedCopy.reconnect([savedCopy])
withSavedCopy.applicationExited(21)
precondition(withSavedCopy.destination(for: editor)?.id == group.id,
             "a confirmed exit takes precedence over an unmatched profile record")
withSavedCopy.submit(withSavedCopy.group(id: group.id)!.returning(item(52, editor))!)
precondition(withSavedCopy.group(id: savedCopy.id) == savedCopy && withSavedCopy.owner(of: 52)?.id == group.id)

var ordered = group
ordered.replaceApps(with: [item(10, .bundle("first")), item(11, editor), item(12, other)])
ordered.markExited(11)
ordered.replaceApps(with: [item(12, other)])
precondition(ordered.returning(item(23, editor))?.apps == [item(23, editor), item(12, other)],
             "removing a preceding member preserves order")
store.applicationExited(21)
store.submit(another)
precondition(store.group(id: group.id)?.waitingApps.isEmpty == true, "manual transfer overrides a pending return")
store.applicationExited(31)
precondition(store.destination(for: editor)?.id == another.id)
var changedLayout = group
changedLayout.layout.choose(.quadrants, members: [11, 12])
changedLayout.layout.assign(11, to: 3)
changedLayout.markExited(11)
changedLayout.layout.choose(.columns, members: [12])
precondition(changedLayout.returning(item(44, editor))?.layout.region(for: 44) == 0,
             "a removed quadrant must fall back to a valid tile")
print("PASS: restart, original order and tile, last exit, manual transfer, dissolution and ambiguous identities")
