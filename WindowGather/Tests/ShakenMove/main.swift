import AppKit

func member(_ pid: pid_t, _ id: CGWindowID?) -> GatheredAppItem {
    GatheredAppItem(pid: pid, name: "Editor", preferredTitle: "Untitled", windowID: id)
}

var failures = 0
func check(_ condition: Bool, _ label: String) {
    if !condition { print("FAIL: " + label); failures += 1 }
}

let selected = member(40, 102)
let sibling = member(40, 101)
let other = member(50, 102)
let display = MenuBarDisplay(id: "external", name: "Monitor",
    frame: CGRect(x: -1800, y: 0, width: 1800, height: 1000),
    visibleFrame: CGRect(x: -1800, y: 85, width: 1800, height: 885),
    bounds: CGRect(x: -1800, y: 0, width: 1800, height: 1000), barHeight: 30, rightOfNotch: nil)
let dock = CGRect(x: -1750, y: 910, width: 1700, height: 80)
let stage = WindowGatherStage(display: display, dock: dock)
let destination = WindowGatherLocation(displayID: display.id, spaceID: 7)
var store = WindowGatherGroups()
var source = store.create(at: .init(displayID: "internal", spaceID: 1), customFrame: nil,
                          mode: .maximized, layout: WindowGatherLayout())
source.replaceApps(with: [sibling, member(41, 100)])
store.submit(source)
var group = store.create(at: destination, customFrame: nil, mode: .tiled, layout: WindowGatherLayout())
group.replaceApps(with: [member(1, 111), member(2, 112)])
group.layout.setDivider(vertical: true, fraction: 0.4, stageSize: stage.usable.size)
_ = group.layout.assign(2, to: 0)
store.submit(group)
typealias Move = WindowGatherPlacement.ShakenMove
let move = Move(item: selected, into: group)!
let proposed = move.target
check(proposed.apps == group.apps + [selected] && proposed.activePID == selected.pid, "keep members and focus the selected window")
check(proposed.layout.columnDividers == group.layout.columnDividers && proposed.layout.region(for: 2) == 0,
      "existing layout stays intact")
let slot = proposed.frame(for: selected.pid, in: stage.frame(for: proposed, display: display))
check(slot == CGRect(x: -1800, y: 30, width: 720, height: 880) && !slot.intersects(dock), "first tile above Dock")
check(move.accepts(slot, on: display, stage: stage), "verified first tile")
check(!move.accepts(slot.offsetBy(dx: 730, dy: 0), on: display, stage: stage), "another tile is not success")
check(!move.accepts(slot.offsetBy(dx: 0, dy: 1), on: display, stage: stage), "Dock overlap is not success")
check(move.accepts(CGRect(origin: slot.origin, size: CGSize(width: 800, height: 840)), on: display, stage: stage),
      "a constrained size anchored to the first tile is allowed")
check(!move.confirms([sibling], live: group), "different window with same PID and title")
check(!move.confirms([other], live: group), "different PID with same window ID")
check(!move.confirms([selected, sibling], live: group), "only the selected window may move")
check(!move.confirms([], live: group) && !move.confirms([selected], live: nil), "failed move or dissolved group")
check(store.groups == [source, group], "no ownership change before confirmation")
check(Move(item: member(40, nil), into: group) == nil && Move(item: member(40, 0), into: group) == nil,
      "missing or null window ID")
check(move.confirms([selected], live: group), "confirmed exact window")
store.submit(proposed)
check(store.group(id: source.id)?.apps == [member(41, 100)] && store.owner(of: 40)?.id == group.id,
      "transfer one PID and preserve the rest of the source")
var full = proposed
full.mode = .maximized
check(!move.confirms([selected], live: full), "destination changed while moving")
let updated = Move(item: sibling, into: full)!.target
check(updated.apps == group.apps + [sibling], "update in place for the same PID")
check(updated.frame(for: 40, in: stage.frame(for: updated, display: display)) == stage.usable,
      "maximized group fills the usable area")
if failures > 0 { exit(1) }
print("PASS: exact single-window transfer, group ownership, first tile, focus, maximized and Dock bounds")
