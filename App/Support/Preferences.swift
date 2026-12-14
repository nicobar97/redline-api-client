import Foundation

/// Every `UserDefaults` key the app uses, so `@AppStorage` call sites and model
/// reads can never drift apart through a typo.
enum PreferenceKey {
    static let appearance = "redline.appearance"
    static let accent = "redline.accent"
    static let prettyResponses = "redline.prettyResponses"
    static let settingsTab = "redline.settingsTab"
    static let pollOnLaunch = "redline.pollOnLaunch"
    static let allowInsecureHTTP = "redline.allowInsecureHTTP"
    static let allowPrivateNetworks = "redline.allowPrivateNetworks"
}

/// Typed read access to the user's preferences. Toggles that default to *on*
/// treat a missing key as `true`, matching the `@AppStorage` defaults in Settings.
struct AppPreferences {
    var defaults: UserDefaults = .standard

    var pollOnLaunch: Bool { bool(PreferenceKey.pollOnLaunch, default: true) }
    var allowsInsecureHTTP: Bool { bool(PreferenceKey.allowInsecureHTTP, default: true) }
    var allowsPrivateNetworks: Bool { bool(PreferenceKey.allowPrivateNetworks, default: true) }

    private func bool(_ key: String, default value: Bool) -> Bool {
        defaults.object(forKey: key) == nil ? value : defaults.bool(forKey: key)
    }
}
