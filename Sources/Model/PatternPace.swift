import Foundation

// Shared with PacePreview. Changing the suggested order never initiates an edit.
enum PatternPace {
    static func save(_ pace: SilenceCutPace, for id: UUID?, defaults: UserDefaults = .standard) {
        guard let id else { return }
        defaults.set(pace.rawValue, forKey: "vm.pace." + id.uuidString)
    }

    static func ordered(_ id: UUID?, defaults: UserDefaults = .standard) -> [SilenceCutPace] {
        let all = SilenceCutPace.allCases
        guard let id, let raw = defaults.string(forKey: "vm.pace." + id.uuidString),
              let saved = SilenceCutPace(rawValue: raw) else { return all }
        return [saved] + all.filter { $0 != saved }
    }
}
