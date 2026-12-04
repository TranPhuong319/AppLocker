//
//  AppUpdater.swift
//  AppLocker
//
//  Created by Doe Phương on 26/8/25.
//

import AppKit
import Foundation
import os
import Sparkle

// MARK: - UpdaterDelegate (SINGLE INSTANCE, NO SINGLETON)
final class UpdaterDelegate: NSObject, SPUUpdaterDelegate, @unchecked Sendable {
    private struct State: Sendable {
        var betaFeedURL: String?
        var hasNoActiveBetaRelease: Bool = false
        var channel: Channel = .stable
        var downloadState: UpdateDownloadState = .notDownloaded
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    var betaFeedURL: String? {
        get { stateLock.withLock { $0.betaFeedURL } }
        set { stateLock.withLock { $0.betaFeedURL = newValue } }
    }

    var hasNoActiveBetaRelease: Bool {
        get { stateLock.withLock { $0.hasNoActiveBetaRelease } }
        set { stateLock.withLock { $0.hasNoActiveBetaRelease = newValue } }
    }

    var channel: Channel {
        get { stateLock.withLock { $0.channel } }
        set { stateLock.withLock { $0.channel = newValue } }
    }

    var downloadState: UpdateDownloadState {
        get { stateLock.withLock { $0.downloadState } }
        set { stateLock.withLock { $0.downloadState = newValue } }
    }

    // Gate checks until beta feed resolution completes (prevents launch fallback to Stable).
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        do {
            try stateLock.withLock { state in
                try UpdatePolicy.validateUpdateCheck(
                    channel: state.channel,
                    betaFeedURL: state.betaFeedURL,
                    hasNoActiveBetaRelease: state.hasNoActiveBetaRelease
                )
            }
        } catch {
            if updateCheck == .updatesInBackground {
                Logfile.app.info("[Updater] Deferring background check until beta feed is resolved.")
                Task { @MainActor in
                    AppUpdater.shared.handleDeferredBetaBackgroundCheck()
                }
            }
            throw error
        }
    }

    // Feed URL override
    func feedURLString(for updater: SPUUpdater) -> String? {
        stateLock.withLock { state in
            UpdatePolicy.feedURLString(channel: state.channel, betaFeedURL: state.betaFeedURL)
        }
    }

    // MARK: Sparkle callbacks

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.downloadState = .notDownloaded
            AppUpdater.shared.handleFoundUpdate(item)
            NotificationCenter.default.post(name: .appLockerPendingUpdateDidChange, object: item)
        }
    }

    func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.downloadState = .downloaded
            NotificationCenter.default.post(name: .appLockerPendingUpdateDidChange, object: item)
        }
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        Task { @MainActor [weak self] in
            self?.downloadState = .notDownloaded
            AppUpdater.shared.handleNoUpdateFound()
            NotificationCenter.default.post(name: .appLockerPendingUpdateDidChange, object: nil)
        }
    }

    func updater(
        _ updater: SPUUpdater,
        userDidMake choice: SPUUserUpdateChoice,
        forUpdate updateItem: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if choice == .skip {
                self.downloadState = .notDownloaded
                AppUpdater.shared.handleNoUpdateFound()
                NotificationCenter.default.post(name: .appLockerPendingUpdateDidChange, object: nil)
            }
        }
    }
}

// MARK: - AppUpdater (OWNER OF DELEGATE)
@MainActor
final class AppUpdater: NSObject {

    static let shared = AppUpdater()

    let delegate: UpdaterDelegate
    let updaterController: SPUStandardUpdaterController
    private let betaFeedResolver = BetaFeedResolver()
    private var hasDeferredBackgroundCheck = false

    private override init() {
        let delegate = UpdaterDelegate()
        self.delegate = delegate

        self.updaterController = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: delegate,
            userDriverDelegate: nil
        )

        super.init()
        #if DEBUG
        updaterController.updater.updateCheckInterval = 600
        #endif
        delegate.channel = UpdatePolicy.channel(
            from: UserDefaults.standard.string(forKey: "updateChannel")
        )
        observeUserDefaults()

        updaterController.startUpdater()
        if delegate.channel == .beta {
            Task { @MainActor [weak self] in
                _ = await self?.fetchLatestBeta()
            }
        }
    }

    // MARK: - Channel sync (SOURCE OF TRUTH = UserDefaults)

    private func syncChannelFromDefaults() {
        let saved = UserDefaults.standard.string(forKey: "updateChannel")
        let newChannel = UpdatePolicy.channel(from: saved)
        guard newChannel != delegate.channel else { return }
        delegate.channel = newChannel
        if newChannel == .beta, delegate.betaFeedURL == nil, !delegate.hasNoActiveBetaRelease {
            Task { @MainActor [weak self] in
                _ = await self?.fetchLatestBeta()
            }
        } else if hasDeferredBackgroundCheck {
            hasDeferredBackgroundCheck = false
            updaterController.updater.resetUpdateCycle()
        }
    }

    private func observeUserDefaults() {
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncChannelFromDefaults()
            }
        }
    }

    // MARK: - Update checks

    func checkForUpdates() {
        if delegate.channel == .beta {
            hasDeferredBackgroundCheck = false
            Task { @MainActor [weak self] in
                guard let self else { return }
                let resolved = await self.fetchLatestBeta()
                let hasNoBeta = self.betaFeedResolver.hasNoActiveBetaRelease
                guard resolved || hasNoBeta || self.delegate.betaFeedURL != nil else {
                    Logfile.app.error("[Updater] Aborting manual beta update check: beta feed unavailable.")
                    AlertShow.showInfo(
                        title: String(localized: "Update Check Failed"),
                        message: String(
                            localized: """
                            Could not fetch the Beta update feed from GitHub. \
                            Please check your internet connection or try again later.
                            """
                        ),
                        style: .warning
                    )
                    return
                }
                self.updaterController.checkForUpdates(nil)
            }
        } else {
            updaterController.checkForUpdates(nil)
        }
    }

    // MARK: - Beta appcast fetch

    func handleDeferredBetaBackgroundCheck() {
        guard delegate.channel == .beta else { return }
        hasDeferredBackgroundCheck = true
        Task { @MainActor [weak self] in
            _ = await self?.fetchLatestBeta()
        }
    }

    private func fetchLatestBeta() async -> Bool {
        let previousFallback = betaFeedResolver.hasNoActiveBetaRelease
        let previousFetchFailed = betaFeedResolver.lastBetaFetchFailed
        let success = await betaFeedResolver.fetchLatestBeta()
        delegate.betaFeedURL = betaFeedResolver.currentBetaFeedURL
        delegate.hasNoActiveBetaRelease = betaFeedResolver.hasNoActiveBetaRelease
        if betaFeedResolver.hasNoActiveBetaRelease != previousFallback
            || betaFeedResolver.lastBetaFetchFailed != previousFetchFailed {
            NotificationCenter.default.post(name: .appLockerBetaFallbackDidChange, object: nil)
        }
        if hasDeferredBackgroundCheck,
           delegate.channel == .beta,
           delegate.betaFeedURL != nil || delegate.hasNoActiveBetaRelease {
            hasDeferredBackgroundCheck = false
            updaterController.updater.resetUpdateCycle()
        }
        return success
    }

    // MARK: - Exposed state

    var downloadState: UpdateDownloadState { delegate.downloadState }
    var isBetaUsingStableFallback: Bool {
        delegate.channel == .beta && betaFeedResolver.hasNoActiveBetaRelease
    }
    var isBetaFeedFetchFailed: Bool {
        delegate.channel == .beta && betaFeedResolver.lastBetaFetchFailed && delegate.betaFeedURL == nil
    }

    private(set) var availableUpdateVersion: String?
    var hasAvailableUpdate: Bool { availableUpdateVersion != nil }

    func handleFoundUpdate(_ item: SUAppcastItem) {
        let displayVer = item.displayVersionString
        let buildVer = item.versionString
        self.availableUpdateVersion = (displayVer != buildVer) ? "\(displayVer) (\(buildVer))" : displayVer
    }

    func handleNoUpdateFound() {
        self.availableUpdateVersion = nil
    }

    var automaticallyChecksForUpdates: Bool {
        get { updaterController.updater.automaticallyChecksForUpdates }
        set { updaterController.updater.automaticallyChecksForUpdates = newValue }
    }

    var automaticallyDownloadsUpdates: Bool {
        get { updaterController.updater.automaticallyDownloadsUpdates }
        set { updaterController.updater.automaticallyDownloadsUpdates = newValue }
    }
}

extension Notification.Name {
    static let appLockerBetaFallbackDidChange = Notification.Name("appLockerBetaFallbackDidChange")
}
