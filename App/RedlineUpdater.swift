import Foundation
import Sparkle

/// Owns the Sparkle controller for the lifetime of the app.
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
