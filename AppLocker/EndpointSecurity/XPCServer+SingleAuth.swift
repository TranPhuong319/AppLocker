//
//  XPCServer+SingleAuth.swift
//  AppLocker
//
//  Created by Doe Phương on 4/11/26.
//

import Foundation
import LocalAuthentication
import os

// MARK: - Single App Authentication Extension

extension AuthCoordinator {
    @MainActor
    func processIncomingQueue() {
        pendingDebounceTask?.cancel()
        pendingDebounceTask = nil
        guard !pendingApps.isEmpty, !isAuthenticating, !dependencies.isBatchWindowVisible() else { return }

        if pendingApps.count == 1 {
            let app = pendingApps[0]
            phase = .single(pid: app.pid, upgradingToBatch: false)

            startSingleAppWatchdog(for: app)

            let reason = String(format: String(localized: "open %@"), app.name)
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let success = try await self.dependencies.authenticate(reason)
                    self.handleSingleAppAuthResult(app: app, success: success, error: nil)
                } catch {
                    self.handleSingleAppAuthResult(app: app, success: false, error: error)
                }
            }
        } else {
            startOrResetCountdownTimer()
            dependencies.showBatchWindow()
        }
    }

    @MainActor
    private func startSingleAppWatchdog(for app: PendingAppItem) {
        singleAppWatchdogTask?.cancel()
        let configuredSeconds = dependencies.userDefaults.integer(forKey: "batchAuthCountdownSeconds")
        let timeoutSeconds: Double = configuredSeconds > 0 ? Double(configuredSeconds) : 30.0

        singleAppWatchdogTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await self.dependencies.sleep(.seconds(timeoutSeconds))
            guard !Task.isCancelled,
                  self.isAuthenticatingSingleApp,
                  self.pendingApps.contains(where: { $0.id == app.id }) else {
                return
            }
            let currentApp = self.pendingApps.first(where: { $0.id == app.id }) ?? app
            Logfile.appXPC.warning(
                """
                [Auth] Single app watchdog timeout (\(timeoutSeconds)s) reached for \
                \(currentApp.name, privacy: .public) (PIDs \(currentApp.pids, privacy: .public)). \
                Cancelling LAContext to release suspended process.
                """
            )
            self.dependencies.cancelAuth()

            // Safety fallback: If LAContext doesn't resume within 2 seconds, force rejection
            try? await self.dependencies.sleep(.seconds(2))
            guard !Task.isCancelled,
                  self.isAuthenticatingSingleApp,
                  self.pendingApps.contains(where: { $0.id == app.id }) else {
                return
            }
            let fallbackApp = self.pendingApps.first(where: { $0.id == app.id }) ?? app
            Logfile.appXPC.error(
                "[Auth] LAContext did not resume continuation in time. Force rejecting PIDs: \(fallbackApp.pids)"
            )
            self.handleSingleAppAuthResult(app: fallbackApp, success: false, error: nil)
        }
    }

    @MainActor
    private func handleSingleAppAuthResult(app: PendingAppItem, success: Bool, error: Error? = nil) {
        if self.isUpgradingToBatch {
            self.singleAppWatchdogTask?.cancel()
            self.singleAppWatchdogTask = nil
            self.phase = .idle
            handleBatchUpgradeAuthResult(app: app, success: success)
            return
        }

        // Guard before touching phase/watchdog so a late completion from an expired session
        // cannot clobber a newer active authentication session
        guard let currentApp = self.pendingApps.first(where: { $0.id == app.id }),
              !self.isAuthenticatingSingleApp || currentApp.pids.contains(self.currentSingleAppPID ?? -1) else {
            return
        }

        self.singleAppWatchdogTask?.cancel()
        self.singleAppWatchdogTask = nil
        self.phase = .idle

        self.pendingApps.removeAll { $0.id == app.id }

        if success {
            self.lastAuthTimestampsByPath[currentApp.path] = Date()
            Logfile.appXPC.notice(
                "[Auth] Auth OK for \(currentApp.name, privacy: .public) (PIDs: \(currentApp.pids, privacy: .public))"
            )
            LockES.shared.updateCDHashIfNeeded(for: currentApp.path, cdhash: currentApp.cdhash)
            self.dependencies.processPendingApps(
                currentApp.pids,
                [],
                AuthDecisionReason.userApprove.rawValue
            )
        } else {
            handleSingleAppRejection(app: currentApp, error: error)
        }

        if !self.pendingApps.isEmpty {
            self.processIncomingQueue()
        }
    }

    @MainActor
    private func handleSingleAppRejection(app: PendingAppItem, error: Error?) {
        let rejectionReason: String
        if let laError = error as? LAError, laError.code == .userCancel {
            rejectionReason = AuthDecisionReason.userCancel.rawValue
            Logfile.appXPC.notice(
                """
                [Auth] Cancelled by user. Rejecting PIDs: \(app.pids, privacy: .public) \
                (\(app.name, privacy: .public))
                """
            )
        } else if let laError = error as? LAError, laError.code == .appCancel {
            rejectionReason = AuthDecisionReason.timeout.rawValue
            Logfile.appXPC.notice(
                """
                [Auth] Watchdog timeout cancelled prompt. Rejecting PIDs: \(app.pids, privacy: .public) \
                (\(app.name, privacy: .public))
                """
            )
        } else if let error {
            rejectionReason = AuthDecisionReason.userCancel.rawValue
            Logfile.appXPC.error(
                """
                [Auth] Auth failed with error: \(error.localizedDescription, privacy: .public). \
                Rejecting PIDs: \(app.pids, privacy: .public)
                """
            )
        } else {
            rejectionReason = AuthDecisionReason.timeout.rawValue
            Logfile.appXPC.notice(
                "[Auth] Watchdog timeout forced rejection for PIDs: \(app.pids, privacy: .public)"
            )
        }
        self.dependencies.processPendingApps(
            [],
            app.pids,
            rejectionReason
        )
    }

    @MainActor
    private func handleBatchUpgradeAuthResult(app: PendingAppItem, success: Bool) {
        self.phase = .idle
        self.singleAppWatchdogTask?.cancel()
        self.singleAppWatchdogTask = nil
        let currentApp = self.pendingApps.first(where: { $0.id == app.id }) ?? app
        if success {
            self.lastAuthTimestampsByPath[currentApp.path] = Date()
            self.pendingApps.removeAll { $0.id == app.id }
            LockES.shared.updateCDHashIfNeeded(for: currentApp.path, cdhash: currentApp.cdhash)
            self.dependencies.processPendingApps(
                currentApp.pids,
                [],
                AuthDecisionReason.userApprove.rawValue
            )
        }
        if !self.pendingApps.isEmpty {
            self.processIncomingQueue()
        }
    }
}
