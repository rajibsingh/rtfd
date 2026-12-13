import Foundation
import Observation

/// User preferences persisted in `UserDefaults`.
@MainActor
@Observable
final class AppPreferences {
    private enum Keys {
        static let viKeybindingsEnabled = "rtfd.viKeybindingsEnabled"
    }

    private let defaults: UserDefaults

    var viKeybindingsEnabled: Bool {
        didSet {
            defaults.set(viKeybindingsEnabled, forKey: Keys.viKeybindingsEnabled)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.viKeybindingsEnabled = defaults.bool(forKey: Keys.viKeybindingsEnabled)
    }
}
