import Foundation

enum FinderMenuPreferences {
    static let suite = "local.xtools.findermenu"
    static let key = "disabledCommands"
    static func refresh(suite: String = FinderMenuPreferences.suite) -> Set<String> {
        CFPreferencesAppSynchronize(suite as CFString)
        return read(suite)
    }

    static var disabled: Set<String> { read(suite) }

    private static func read(_ suite: String) -> Set<String> {
        let saved = CFPreferencesCopyAppValue(key as CFString, suite as CFString) as? [String]
        return saved.map(Set.init) ?? Set(FinderCommand.allCases.filter { !$0.defaultVisible }.map(\.rawValue))
    }

    static func isEnabled(_ command: FinderCommand) -> Bool { !disabled.contains(command.rawValue) }

    static func save(_ disabled: Set<String>) -> Bool {
        CFPreferencesSetAppValue(key as CFString, disabled.sorted() as CFArray, suite as CFString)
        guard CFPreferencesAppSynchronize(suite as CFString) else { return false }
        return true
    }
}
