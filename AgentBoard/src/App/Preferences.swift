import Foundation

@MainActor
struct Preferences {
    private let defaults: UserDefaults
    private let displayKey = "preferredBoardDisplay"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var preferredDisplayID: String? {
        get { defaults.string(forKey: displayKey) }
        nonmutating set { defaults.set(newValue, forKey: displayKey) }
    }
}
