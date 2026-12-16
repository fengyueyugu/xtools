import CoreGraphics
import Darwin

struct MenuBarIconPosition {
    let owner: pid_t
    let identifier: String?
    let frame: CGRect?
}

enum MenuBarVisibility {
    static func assess(items: [MenuBarIconPosition], slots: [MenuBarIconPosition], overflow: CGRect?,
                       barFrame: CGRect, on display: MenuBarDisplay, displays: [MenuBarDisplay])
        -> (visible: Set<Int>, hidden: Set<Int>) {
        let leadingLimit = max(display.statusArea.minX, overflow?.maxX ?? display.statusArea.minX)
        let valid = slots.filter { slot in
            guard let frame = slot.frame, frame.width > 1, frame.height > 1 else { return false }
            return frame.minX >= leadingLimit - 1 && frame.maxX <= display.statusArea.maxX + 1 &&
                abs(frame.minY - barFrame.minY) < 3 && frame.maxY <= barFrame.maxY + 2
        }
        // MenuBarAgent keeps some overflowed entries at overlapping positions.
        // A slot sharing its physical space with another icon is not proof of visibility.
        let distinct = valid.enumerated().compactMap { index, slot -> MenuBarIconPosition? in
            guard let frame = slot.frame else { return nil }
            let overlaps = valid.enumerated().contains { otherIndex, other in
                guard index != otherIndex, let otherFrame = other.frame else { return false }
                let overlap = frame.intersection(otherFrame)
                return !overlap.isNull && overlap.width > 2 && overlap.height > 2
            }
            return overlaps ? nil : slot
        }
        let indicesByOwner = Dictionary(grouping: items.indices, by: { items[$0].owner })
        var visible = Set<Int>()
        for (owner, rendered) in Dictionary(grouping: distinct, by: \.owner) {
            guard let indices = indicesByOwner[owner] else { continue }
            let knownIdentifiers = Set(indices.compactMap { items[$0].identifier })
            if indices.count == rendered.count && rendered.allSatisfy({ $0.identifier.map(knownIdentifiers.contains) ?? true }) {
                visible.formUnion(indices)
                continue
            }
            var resolvedSlots = Set<Int>()
            for (index, slot) in rendered.enumerated() {
                guard let identifier = slot.identifier else { continue }
                let matches = indices.filter { items[$0].identifier == identifier && !visible.contains($0) }
                if matches.count == 1, let only = matches.first {
                    visible.insert(only)
                    resolvedSlots.insert(index)
                }
            }
            for (index, slot) in rendered.enumerated() where !resolvedSlots.contains(index) && slot.identifier == nil {
                guard let slotFrame = slot.frame else { continue }
                let matches = indices.filter { candidate in
                    guard !visible.contains(candidate), let frame = items[candidate].frame else { return false }
                    let center = CGPoint(x: frame.midX, y: frame.midY)
                    guard let original = displays.first(where: { $0.statusArea.contains(center) }) else { return false }
                    let projectedX = center.x - original.bounds.maxX + display.bounds.maxX
                    return abs(projectedX - slotFrame.midX) < 2 && frame.width <= slotFrame.width + 3
                }
                if matches.count == 1, let only = matches.first { visible.insert(only) }
            }
        }
        let usableSlotsByOwner = Dictionary(grouping: valid, by: \.owner)
        var hidden = Set<Int>()
        for (owner, indices) in indicesByOwner {
            let matched = indices.filter(visible.contains).count
            // An unmatched slot inside the usable area could still represent
            // one of this owner's icons. Keep those ambiguous items in All.
            if matched == usableSlotsByOwner[owner, default: []].count {
                hidden.formUnion(indices.filter { !visible.contains($0) })
            }
        }
        return (visible, hidden)
    }
}
