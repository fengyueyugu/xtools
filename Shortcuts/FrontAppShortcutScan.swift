import AppKit
import Foundation

struct FrontAppShortcutMatch: Identifiable, Equatable {
    enum Rank: Int, Comparable {
        case exact = 0
        case prefix = 1
        case contains = 2

        static func < (lhs: Rank, rhs: Rank) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    var id: String { "\(fact.owner)|\(fact.chord.displayName)|\(fact.action)|\(fact.source)|\(fact.path)" }
    let fact: ShortcutFact
    let rank: Rank
    let isLiveSource: Bool
}

enum FrontAppShortcutScan {
    static func scan(
        _ app: ShortcutRunningApp,
        map: ShortcutKeyMap,
        trusted: Bool,
        liveSeconds: Double = 1.0,
        liveNodeLimit: Int = 1600
    ) -> ShortcutReport {
        var report = ShortcutReport()
        report.trusted = trusted
        report.runningIDs = [app.id]
        report.appNames[app.id] = app.name

        let inventory = AppShortcutScan.inventory(running: [app], scope: .running, report: &report)
        if let installed = inventory.first {
            AppShortcutScan.scan(app: installed, layout: map, common: [:], report: &report)
        }
        if trusted {
            LiveShortcutMenus.scan(app, map: map, seconds: liveSeconds, nodeLimit: liveNodeLimit, report: &report)
        } else {
            report.unavailable[app.id] = "未授予辅助功能权限，当前仅显示离线菜单与偏好配置。"
        }

        // Filter strictly to target app & deduplicate preferring live menu records
        report.facts = deduplicatePreferringLive(
            report.facts.filter { $0.owner == app.id }
        )
        return report
    }

    static func deduplicatePreferringLive(_ facts: Set<ShortcutFact>) -> Set<ShortcutFact> {
        struct Key: Hashable {
            let owner: String
            let chord: ShortcutChord
            let actionKey: String
        }
        var chosen: [Key: ShortcutFact] = [:]
        for fact in facts {
            let normAction = fact.action
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let key = Key(owner: fact.owner, chord: fact.chord, actionKey: normAction)
            if let existing = chosen[key] {
                let existingLive = existing.source == "运行中菜单"
                let candidateLive = fact.source == "运行中菜单"
                if candidateLive && !existingLive {
                    chosen[key] = fact
                } else if candidateLive == existingLive && fact.path.count > existing.path.count {
                    chosen[key] = fact
                }
            } else {
                chosen[key] = fact
            }
        }
        return Set(chosen.values)
    }
}

enum FrontAppShortcutSearch {
    static func match(_ query: String, in report: ShortcutReport, ownerID: String? = nil) -> [FrontAppShortcutMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let normQuery = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)

        let scopedFacts: [ShortcutFact]
        if let ownerID {
            scopedFacts = report.facts.filter { $0.owner == ownerID }
        } else {
            scopedFacts = Array(report.facts)
        }

        let deduped = FrontAppShortcutScan.deduplicatePreferringLive(Set(scopedFacts))
        var matches: [FrontAppShortcutMatch] = []

        for fact in deduped {
            let isLive = fact.source == "运行中菜单"
            if normQuery.isEmpty {
                matches.append(FrontAppShortcutMatch(fact: fact, rank: .exact, isLiveSource: isLive))
                continue
            }
            let normAction = fact.action.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            let normPath = fact.path.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            let normChord = fact.chord.displayName.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)

            let rank: FrontAppShortcutMatch.Rank?
            if normAction == normQuery || normChord == normQuery {
                rank = .exact
            } else if normAction.hasPrefix(normQuery) || normPath.hasPrefix(normQuery) {
                rank = .prefix
            } else if normAction.contains(normQuery) || normPath.contains(normQuery) || normChord.contains(normQuery) {
                rank = .contains
            } else {
                rank = nil
            }
            if let rank {
                matches.append(FrontAppShortcutMatch(fact: fact, rank: rank, isLiveSource: isLive))
            }
        }

        return matches.sorted { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            if lhs.isLiveSource != rhs.isLiveSource { return lhs.isLiveSource }
            let cmp = lhs.fact.action.localizedStandardCompare(rhs.fact.action)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.fact.chord.displayName < rhs.fact.chord.displayName
        }
    }
}
