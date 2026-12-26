import Foundation
import Sparkle

/// Rabbit already showed the release and obtained the user's consent. Keep
/// Sparkle's native progress, cancellation, authorization and error windows.
@MainActor
final class UpdateInstaller: SPUStandardUserDriver, SPUUpdaterDelegate {
    static let shared = UpdateInstaller(hostBundle: .main, delegate: nil)

    private var selected: AppUpdate?
    private var updater: SPUUpdater?

    static func canInstall(_ update: AppUpdate) -> Bool {
        Bundle.main.bundleIdentifier == About.bundleIdentifier &&
        update.appcastURL != nil && update.downloadURL != nil
    }

    func install(_ update: AppUpdate) throws {
        guard Self.canInstall(update) else { throw URLError(.badServerResponse) }
        if let updater, updater.sessionInProgress {
            updater.checkForUpdates() // Bring the in-progress installation to the front.
            return
        }
        selected = update
        if updater == nil {
            let engine = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
            engine.automaticallyChecksForUpdates = false
            engine.automaticallyDownloadsUpdates = false
            try engine.start()
            updater = engine
        }
        updater?.checkForUpdates()
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        selected?.appcastURL?.absoluteString
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard updateCheck == .updates, selected != nil else { throw URLError(.cancelled) }
    }

    func updater(
        _ updater: SPUUpdater,
        shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        TrackMetadataEditorViewModel.postponeWhileSaving(installHandler)
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        guard updateCheck == .updates, let selected,
              item.signingValidationStatus == .succeeded, !item.isInformationOnlyUpdate,
              item.versionString == selected.version, item.displayVersionString == selected.version,
              item.fileURL == selected.downloadURL else {
            throw URLError(.badServerResponse)
        }
    }

    override func showUpdateFound(
        with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        // Close the feed-check progress window without asking for consent twice.
        super.dismissUpdateInstallation()
        guard state.userInitiated, let selected, item.versionString == selected.version,
              item.fileURL == selected.downloadURL, item.signingValidationStatus == .succeeded,
              !item.isInformationOnlyUpdate else {
            reply(.dismiss)
            return
        }
        reply(.install)
    }

    override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        reply(.install)
    }
}
