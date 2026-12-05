//
//  XPCServer+Batch.swift
//  AppLocker
//
//  Created by Doe Phương on 4/10/26.
//

import AppKit
import Foundation
import LocalAuthentication
import OSLog

// MARK: - Batch Authentication & Notifications Extension

extension AuthCoordinator {
    var configuredAuthTimeoutSeconds: Int {
        let configured = dependencies.userDefaults.integer(forKey: "batchAuthCountdownSeconds")
        return configured > 0 ? configured : 30
    }

    @MainActor
    func scheduleAuthWatchdog(
        isStillActive: @escaping @MainActor (AuthCoordinator) -> Bool,
        onTimeout: @escaping @MainActor (AuthCoordinator, Double) -> Void,
        onForceFallback: @escaping @MainActor (AuthCoordinator) -> Void
    ) {
        authWatchdogTask?.cancel()
        let timeoutSeconds = Double(configuredAuthTimeoutSeconds)
        authWatchdogTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await self.dependencies.sleep(.seconds(timeoutSeconds))
            guard !Task.isCancelled, isStillActive(self) else { return }
            onTimeout(self, timeoutSeconds)
            self.dependencies.cancelAuth()

            // Safety fallback: If LAContext doesn't resume within 2 seconds, force rejection
            try? await self.dependencies.sleep(.seconds(2))
            guard !Task.isCancelled, isStillActive(self) else { return }
            onForceFallback(self)
        }
    }

    @MainActor
    func startOrResetCountdownTimer() {
        countdownTask?.cancel()
        remainingSeconds = configuredAuthTimeoutSeconds

        let allPIDs = pendingApps.flatMap(\.pids)
        dependencies.refreshWatchdog(allPIDs)

        countdownTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.remainingSeconds > 0 {
                try? await self.dependencies.sleep(.seconds(1))
                guard !Task.isCancelled else { break }
                self.remainingSeconds -= 1
            }
            if !Task.isCancelled && self.remainingSeconds == 0 {
                Logfile.appXPC.warning("[Auth] Timeout reached! Auto cancelling all pending PIDs.")
                self.handleCancel(reason: AuthDecisionReason.timeout.rawValue)
            }
        }
    }

    @MainActor
    func stopCountdownTimer() {
        countdownTask?.cancel()
        countdownTask = nil
    }

    @MainActor
    func handleAuthenticate() {
        guard !isAuthenticating, !pendingApps.isEmpty else { return }
        stopCountdownTimer()
        batchReAuthTask?.cancel()
        batchReAuthTask = nil

        let selectedApps = pendingApps.filter(\.isSelected)
        guard !selectedApps.isEmpty else {
            let rejectedPIDs = pendingApps.flatMap(\.pids)
            pendingApps.removeAll()
            dependencies.hideBatchWindow()
            dependencies.processPendingApps([], rejectedPIDs, AuthDecisionReason.userCancel.rawValue)
            return
        }

        let sessionID = UUID()
        activeBatchSessionID = sessionID
        phase = .batch(restartingWithNewApps: false)
        dependencies.hideBatchWindow()

        let approvedPIDs = selectedApps.flatMap(\.pids)
        let rejectedPIDs = pendingApps.filter { !$0.isSelected }.flatMap(\.pids)
        self.activeBatchApps = pendingApps
        pendingApps.removeAll()

        dependencies.refreshWatchdog(approvedPIDs + rejectedPIDs)
        startBatchAuthWatchdog(approvedPIDs: approvedPIDs, rejectedPIDs: rejectedPIDs, sessionID: sessionID)

        let reason = String(format: String(localized: "open %d application(s)"), selectedApps.count)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let success: Bool
            var failureReason = AuthDecisionReason.userCancel.rawValue
            do {
                success = try await self.dependencies.authenticate(reason)
            } catch {
                if let laError = error as? LAError, laError.code == .appCancel {
                    failureReason = AuthDecisionReason.timeout.rawValue
                    Logfile.appXPC.notice("[Auth] Batch auth cancelled by app watchdog.")
                } else if let laError = error as? LAError, laError.code == .userCancel {
                    Logfile.appXPC.notice("[Auth] Batch auth cancelled by user.")
                } else {
                    Logfile.appXPC.error("[Auth] Batch auth error: \(error.localizedDescription, privacy: .public)")
                }
                success = false
            }
            self.handleBatchAuthResult(
                success: success,
                approvedPIDs: approvedPIDs,
                rejectedPIDs: rejectedPIDs,
                sessionID: sessionID,
                failureReason: failureReason
            )
        }
    }

    @MainActor
    private func startBatchAuthWatchdog(approvedPIDs: [pid_t], rejectedPIDs: [pid_t], sessionID: UUID) {
        scheduleAuthWatchdog(
            isStillActive: { $0.isAuthenticatingBatch && $0.activeBatchSessionID == sessionID },
            onTimeout: { _, timeoutSeconds in
                Logfile.appXPC.warning(
                    "[Auth] Batch auth watchdog timeout (\(timeoutSeconds)s) reached. Cancelling LAContext."
                )
            },
            onForceFallback: { coordinator in
                Logfile.appXPC.error("[Auth] Batch LAContext did not resume in time. Force rejecting batch PIDs.")
                coordinator.handleBatchAuthResult(
                    success: false,
                    approvedPIDs: approvedPIDs,
                    rejectedPIDs: rejectedPIDs,
                    sessionID: sessionID,
                    failureReason: AuthDecisionReason.timeout.rawValue
                )
            }
        )
    }

    @MainActor
    private func handleBatchAuthResult(
        success: Bool,
        approvedPIDs: [pid_t],
        rejectedPIDs: [pid_t],
        sessionID: UUID,
        failureReason: String = AuthDecisionReason.userCancel.rawValue
    ) {
        guard self.isAuthenticatingBatch, self.activeBatchSessionID == sessionID else { return }
        authWatchdogTask?.cancel()
        authWatchdogTask = nil
        activeBatchSessionID = nil

        if !success && isRestartingBatchWithNewApps {
            handleBatchAutoReAuthenticateWithNewApps()
            return
        }

        phase = .idle
        let batchApps = activeBatchApps
        activeBatchApps.removeAll()

        if success {
            let survivingApproved = batchApps
                .filter(\.isSelected)
                .flatMap(\.pids)
                .filter { approvedPIDs.contains($0) }
            let survivingRejected = batchApps
                .filter { !$0.isSelected }
                .flatMap(\.pids)
                .filter { rejectedPIDs.contains($0) }
            handleBatchSuccess(
                batchApps: batchApps,
                approvedPIDs: survivingApproved,
                rejectedPIDs: survivingRejected
            )
        } else {
            handleBatchFailure(batchApps: batchApps, reason: failureReason)
        }

        if !pendingApps.isEmpty {
            processIncomingQueue()
        }
    }

    @MainActor
    private func handleBatchFailure(
        batchApps: [PendingAppItem],
        reason: String = AuthDecisionReason.userCancel.rawValue
    ) {
        let allPIDs = batchApps.flatMap(\.pids)
        guard !allPIDs.isEmpty else { return }
        Logfile.appXPC.warning(
            """
            [Auth] Batch auth failed/cancelled (\(reason, privacy: .public)). \
            Rejecting PIDs: \(allPIDs, privacy: .public)
            """
        )
        dependencies.processPendingApps([], allPIDs, reason)
    }

    @MainActor
    private func handleBatchSuccess(
        batchApps: [PendingAppItem],
        approvedPIDs: [Int32],
        rejectedPIDs: [Int32]
    ) {
        let now = Date()
        batchApps.filter(\.isSelected).forEach { self.lastAuthTimestampsByPath[$0.path] = now }
        Logfile.appXPC.notice(
            """
            [Auth] Batch OK. Approved: \(approvedPIDs, privacy: .public), \
            Rejected: \(rejectedPIDs, privacy: .public)
            """
        )
        let approvedSet = Set(approvedPIDs)
        for app in batchApps where app.isSelected && app.pids.contains(where: { approvedSet.contains($0) }) {
            LockES.shared.updateCDHashIfNeeded(for: app.path, cdhash: app.cdhash)
        }
        let reason = rejectedPIDs.isEmpty
            ? AuthDecisionReason.userApprove.rawValue
            : AuthDecisionReason.userCancel.rawValue
        dependencies.processPendingApps(approvedPIDs, rejectedPIDs, reason)
    }

    @MainActor
    private func handleBatchAutoReAuthenticateWithNewApps() {
        Logfile.appXPC.notice(
            "[Auth] New app arrived during batch auth. Merging into batch and auto re-authenticating..."
        )
        var merged = self.activeBatchApps
        for incoming in self.pendingApps {
            if let idx = merged.firstIndex(where: { $0.path == incoming.path }) {
                merged[idx].isSelected = true
                for pid in incoming.pids where !merged[idx].pids.contains(pid) {
                    merged[idx].pids.append(pid)
                }
            } else {
                merged.append(incoming)
            }
        }
        self.pendingApps = merged
        self.activeBatchApps.removeAll()

        // Delay 250ms for previous LocalAuthentication sheet to fully dismiss, then re-prompt
        batchReAuthTask?.cancel()
        batchReAuthTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await self.dependencies.sleep(.milliseconds(250))
            guard !Task.isCancelled, !self.pendingApps.isEmpty else {
                self.phase = .idle
                self.batchReAuthTask = nil
                return
            }
            self.batchReAuthTask = nil
            self.phase = .idle
            self.handleAuthenticate()
        }
    }

    @MainActor
    func handleCancel(reason: String = AuthDecisionReason.userCancel.rawValue) {
        stopCountdownTimer()
        authWatchdogTask?.cancel()
        authWatchdogTask = nil
        batchReAuthTask?.cancel()
        batchReAuthTask = nil
        activeBatchSessionID = nil
        phase = .idle
        dependencies.hideBatchWindow()
        let allPIDs = (pendingApps + activeBatchApps).flatMap(\.pids)
        pendingApps.removeAll()
        activeBatchApps.removeAll()
        if !allPIDs.isEmpty {
            Logfile.appXPC.notice(
                "[Auth] Cancelled (\(reason, privacy: .public)). Rejecting all PIDs: \(allPIDs, privacy: .public)"
            )
            dependencies.processPendingApps([], allPIDs, reason)
        }
    }
}
