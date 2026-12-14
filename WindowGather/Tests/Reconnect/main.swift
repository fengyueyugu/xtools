import Foundation

let left = WindowGatherLocation(displayID: "Redmi", spaceID: 3)
let right = WindowGatherLocation(displayID: "MSI", spaceID: 3)
let otherDesktop = WindowGatherLocation(displayID: "Redmi", spaceID: 4)

func makeGroup(_ number: Int, _ pids: [pid_t], on screen: WindowGatherLocation = left,
               id: UUID = UUID(), windowOffset: UInt32 = 0, title: String = "") -> WindowGatherGroup {
    var group = WindowGatherGroup(id: id, number: number, location: screen, customFrame: nil,
                                  mode: .maximized, layout: WindowGatherLayout())
    group.replaceApps(with: pids.map {
        GatheredAppItem(pid: $0, name: "App", preferredTitle: title, windowID: UInt32($0) + windowOffset)
    })
    return group
}

func next(_ store: WindowGatherGroups) -> WindowGatherGroup {
    store.create(at: left, customFrame: nil, mode: .maximized, layout: WindowGatherLayout())
}

var failures = 0
func expect(_ condition: Bool, _ detail: String) {
    if !condition { failures += 1; print("FAIL: \(detail)") }
}

var store = WindowGatherGroups()
let unrelated = makeGroup(1, [101])
store.submit(unrelated)
let paired = makeGroup(7, [201, 202])
let single = makeGroup(4, [301], on: right)
try store.reconnect([paired, single])
expect(store.groups == [unrelated, paired, single], "merge preserves unrelated groups and incoming order")
expect(next(store).number == 8, "sparse numbers reserve the number above the highest group")

func reject(_ incoming: [WindowGatherGroup], _ detail: String) {
    var trial = store
    do {
        try trial.reconnect(incoming)
        expect(false, detail)
    } catch {
        expect(error is LocalizedError, "conflict has a localized error")
    }
    expect(trial.groups == store.groups && next(trial).number == next(store).number, "atomic failure: " + detail)
}
let newGroup = makeGroup(12, [401])
reject([newGroup, makeGroup(12, [402])], "duplicate number in batch")
reject([newGroup, makeGroup(13, [401])], "duplicate PID in batch")
reject([newGroup, makeGroup(14, [101])], "PID belongs to an existing group")
reject([newGroup, makeGroup(7, [201, 203])], "different members")
reject([makeGroup(7, [202, 201])], "different member order")
reject([makeGroup(7, [201, 202], windowOffset: 1)], "different windows of the same processes")
reject([makeGroup(7, [201, 202], on: right)], "different display")
reject([makeGroup(7, [201, 202], on: otherDesktop)], "different desktop")
reject([makeGroup(13, [501], id: unrelated.id)], "same local UUID for another group")
reject([makeGroup(13, [])], "empty group")
reject([makeGroup(0, [501])], "invalid group number")
reject([makeGroup(Int.max, [501])], "invalid upper bound")

var replacement = makeGroup(7, [201, 202], title: "New title")
replacement.mode = .tiled
replacement.bringToFront(202)
try store.reconnect([replacement])
try store.reconnect([replacement])
let renewed = store.group(id: paired.id)
expect(renewed?.mode == .tiled && renewed?.activePID == 202 && renewed?.apps == replacement.apps,
       "reimport updates layout, focus and titles without replacing the runtime identity")
expect(store.groups.count == 3 && next(store).number == 8, "reimport does not advance numbering")

var nearLimit = store
try nearLimit.reconnect([makeGroup(Int.max - 1, [601])])
for pid in pid_t(701)...710 {
    var group = next(nearLimit)
    expect((1..<Int.max).contains(group.number) && !nearLimit.groups.contains { $0.number == group.number },
           "new group number is valid and unique even near the integer limit")
    group.replaceApps(with: makeGroup(1, [pid]).apps)
    nearLimit.submit(group)
}
var deferred = WindowGatherGroups()
let waiting = Set([1, 2, 4])
deferred.reserve(waiting)
for pid in pid_t(801)...804 {
    var group = next(deferred)
    expect(!waiting.contains(group.number), "new groups must not overwrite waiting group numbers")
    group.replaceApps(with: makeGroup(1, [pid]).apps)
    deferred.submit(group)
}
if failures > 0 { exit(1) }
print("PASS: sparse numbers, atomic conflicts, exact window identity, idempotent reimport and overflow")
