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
    static let verifyCertificates = "redline.verifyCertificates"
    static let collectionBar = "redline.collectionBar"
    static let tabPreview = "redline.tabPreview"
    static let tabPreviewDelay = "redline.tabPreviewDelay"
}

/// How long the pointer rests on a request tab before its preview opens
/// (Settings ▸ Appearance ▸ Tabs).
enum TabPreviewDelay: Int, CaseIterable, Identifiable {
    case short = 200, medium = 300, long = 600
    static let standard = TabPreviewDelay.short
    var id: Int { rawValue }
    var label: String { "\(rawValue) ms" }
}

/// When the collection bar (above the request tabs) shows (Settings ▸ Appearance).
enum CollectionBarMode: String, CaseIterable, Identifiable {
    case always
    /// Only while the open tabs come from two or more collections (the default).
    case multiple
    case off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .always: return "Always"
        case .multiple: return "With 2+ collections"
        case .off: return "Never"
        }
    }

    /// What the choice does, for the Settings footer.
    var explanation: String {
        switch self {
        case .always: return "Always shows All and each collection with open requests above the tabs."
        case .multiple: return "Shows above the tabs once your open requests come from two or more collections."
        case .off: return "Hidden: every open request shows in one row of tabs."
        }
    }

    /// Whether the bar shows with open tabs from `collectionCount` collections.
    func showsBar(collectionCount: Int) -> Bool {
        switch self {
        case .always: return collectionCount > 0
        case .multiple: return collectionCount > 1
        case .off: return false
        }
    }
}

/// Typed read access to the user's preferences. Toggles that default to *on*
/// treat a missing key as `true`, matching the `@AppStorage` defaults in Settings.
struct AppPreferences {
    var defaults: UserDefaults = .standard

    var pollOnLaunch: Bool { bool(PreferenceKey.pollOnLaunch, default: true) }
    var allowsInsecureHTTP: Bool { bool(PreferenceKey.allowInsecureHTTP, default: true) }
    var allowsPrivateNetworks: Bool { bool(PreferenceKey.allowPrivateNetworks, default: true) }
    /// On unless the user turns it off (Settings ▸ Workspace).
    var verifiesCertificates: Bool { bool(PreferenceKey.verifyCertificates, default: true) }

    private func bool(_ key: String, default value: Bool) -> Bool {
        defaults.object(forKey: key) == nil ? value : defaults.bool(forKey: key)
    }
}
