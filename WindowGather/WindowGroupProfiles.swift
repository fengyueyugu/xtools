import CryptoKit
import Foundation

/// A separate local snapshot for each exact set of attached displays.
@MainActor final class WindowGroupProfiles {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func save(_ groups: [PortableWindowGroup], displays: [MenuBarDisplay]) {
        guard let key = key(for: displays) else { return }
        if groups.isEmpty {
            defaults.removeObject(forKey: key)
            return
        }
        // A failed validation must leave the previous usable snapshot intact.
        guard let data = try? PortableConfigurationCodec.encode(.init(windowGroups: groups)) else { return }
        if defaults.data(forKey: key) != data { defaults.set(data, forKey: key) }
    }

    func load(displays: [MenuBarDisplay]) -> [PortableWindowGroup] {
        guard let key = key(for: displays), let data = defaults.data(forKey: key),
              let decoded = try? PortableConfigurationCodec.decode(data) else { return [] }
        return decoded.configuration.windowGroups ?? []
    }

    private func key(for displays: [MenuBarDisplay]) -> String? {
        // Screen order, main display and resolution may change between visits.
        // Keep display identifiers out of both the portable data and defaults keys.
        let ids = Set(displays.map(\.id))
        guard !ids.isEmpty, !ids.contains(""), let encoded = try? JSONEncoder().encode(ids.sorted()) else { return nil }
        return "windowGather.groupProfiles.v1." + Data(SHA256.hash(data: encoded)).base64EncodedString()
    }
}
