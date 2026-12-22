import Foundation

/// Every text field here holds code: JSON, URLs, headers, tokens. macOS's typing
/// substitutions corrupt it, above all smart quotes, which turned the `"` typed in a
/// body into `“ ”`: no longer JSON. SwiftUI has no modifier for them, but AppKit text
/// views take their initial setting from these defaults.
enum PlainTextInput {
    static let keys = [
        "NSAutomaticQuoteSubstitutionEnabled",
        "NSAutomaticDashSubstitutionEnabled",
        "NSAutomaticTextReplacementEnabled",
        "NSAutomaticSpellingCorrectionEnabled",
        "NSAutomaticPeriodSubstitutionEnabled",
        "NSAutomaticCapitalizationEnabled",
    ]

    /// Set for this app only, at launch, before any text view exists. Set rather than
    /// registered: a registered default loses to the system-wide setting.
    static func apply(to defaults: UserDefaults = .standard) {
        for key in keys { defaults.set(false, forKey: key) }
    }
}
