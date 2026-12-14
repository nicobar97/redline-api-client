import Foundation
import Sparkle

/// Owns the Sparkle controller for the lifetime of the app. Created at launch
/// (see `RedlineApp.init`) so Sparkle's scheduled background checks run.
@MainActor
final class RedlineUpdater {
    static let shared = RedlineUpdater()

    private let controller: SPUStandardUpdaterController

    private init() {
        controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }
}
