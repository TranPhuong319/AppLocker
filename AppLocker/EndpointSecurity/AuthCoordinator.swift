//
//  AuthCoordinator.swift
//  AppLocker
//
//  Created by Doe Phương on 27/9/25.
//

import AppKit
import Foundation
import LocalAuthentication
import Observation
import os

struct PendingAppItem: Identifiable, Hashable, Sendable {
    let id = UUID()
    let name: String
    let path: String
    let cdhash: String
    var pids: [Int32]
    var isSelected: Bool = true

    var pid: Int32 { pids.first ?? 0 }

    init(name: String, path: String, cdhash: String, pid: Int32, isSelected: Bool = true) {
        self.name = name
        self.path = path
        self.cdhash = cdhash
        self.pids = [pid]
        self.isSelected = isSelected
    }
}

enum AuthPhase: Equatable {
    case idle
    case single(pid: Int32?, upgradingToBatch: Bool)
    case batch(restartingWithNewApps: Bool)
}

@MainActor
struct AuthDependencies {
    var userDefaults: UserDefaults = .standard
    var authenticate: (String) async throws -> Bool = {
        try await AuthenticationManager.authenticate(reason: $0, isEndpointSecurity: true)
    }
    var cancelAuth: () -> Void = {
        AuthenticationManager.cancelCurrentAuthentication()
    }
    var processPendingApps: ([Int32], [Int32], String) -> Void = {
        ESXPCClient.shared.processPendingApps(approvedPIDs: $0, rejectedPIDs: $1, rejectionReason: $2) { _ in }
    }
    var refreshWatchdog: ([Int32]) -> Void = {
        ESXPCClient.shared.refreshPendingWatchdog(pids: $0)
    }
    var isBatchWindowVisible: () -> Bool = { false }
    var showBatchWindow: () -> Void = {}
    var hideBatchWindow: () -> Void = {}
    var sendBlockedNotification: (String) -> Void = { _ in }
    var sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
}

@Observable
@MainActor
final class AuthCoordinator {
    static let shared = AuthCoordinator()
    var lastAuthTimestampsByPath: [String: Date] = [:]

    var pendingApps: [PendingAppItem] = []
    var activeBatchApps: [PendingAppItem] = []
    var remainingSeconds: Int = 60
    var pendingDebounceTask: Task<Void, Never>?
    var countdownTask: Task<Void, Never>?
    var singleAppWatchdogTask: Task<Void, Never>?
    var activeBatchSessionID: UUID?
    var batchReAuthTask: Task<Void, Never>?

    var phase: AuthPhase = .idle

    var currentSingleAppPID: Int32? {
        if case .single(let pid, _) = phase { return pid }
        return nil
    }
    var isAuthenticatingSingleApp: Bool {
        if case .single = phase { return true }
        return false
    }
    var isAuthenticatingBatch: Bool {
        if case .batch = phase { return true }
        return false
    }
    var isAuthenticating: Bool {
        phase != .idle
    }
    var isUpgradingToBatch: Bool {
        if case .single(_, let upgrading) = phase { return upgrading }
        return false
    }
    var isRestartingBatchWithNewApps: Bool {
        if case .batch(let restarting) = phase { return restarting }
        return false
    }

    @ObservationIgnored var dependencies = AuthDependencies()

    init() {}

    func handleBlockedExec(name: String, path: String, cdhash: String, pid: Int32) {
        if LockES.shared.isProtectionDisabled {
            Logfile.appXPC.info(
                "[Auth] Protection disabled. Approving PID \(pid, privacy: .public) (\(name, privacy: .public))"
            )
            self.dependencies.processPendingApps([pid], [], AuthDecisionReason.userApprove.rawValue)
            return
        }
        self.addPendingAuth(name: name, path: path, cdhash: cdhash, pid: pid)
    }

    func handleProcessExited(pid: Int32) {
        self.removePendingProcess(pid: pid)
    }

    func resetGracePeriods() {
        self.lastAuthTimestampsByPath.removeAll()
    }

    // MARK: - Process Removal & Cleanup
    func removePendingProcess(pid: Int32) {
        guard pid > 0 else { return }

        let removedFromActive = removePID(pid, from: &activeBatchApps)
        let (removedFromPending, removedSingleApp) = removePIDFromPending(pid)

        if let appName = removedFromActive ?? removedFromPending {
            Logfile.appXPC.info(
                "[Auth] Process exited: \(appName, privacy: .public) (PID: \(pid, privacy: .public))."
            )
        }

        if isAuthenticatingSingleApp && (removedSingleApp || pendingApps.isEmpty) {
            cancelActiveSingleAppPrompt(exitingPID: pid)
        }

        if pendingApps.isEmpty && activeBatchApps.isEmpty {
            resetBatchQueueOnEmpty()
        }
    }

    private func removePID(_ pid: Int32, from items: inout [PendingAppItem]) -> String? {
        var removedName: String?
        for index in items.indices.reversed() {
            guard let pidIdx = items[index].pids.firstIndex(of: pid) else { continue }
            items[index].pids.remove(at: pidIdx)
            if items[index].pids.isEmpty {
                removedName = removedName ?? items[index].name
                items.remove(at: index)
            }
        }
        return removedName
    }

    private func removePIDFromPending(_ pid: Int32) -> (removedName: String?, removedSingleApp: Bool) {
        var removedName: String?
        var removedSingleApp = false
        for index in pendingApps.indices.reversed() {
            guard let pidIdx = pendingApps[index].pids.firstIndex(of: pid) else { continue }
            pendingApps[index].pids.remove(at: pidIdx)
            if pendingApps[index].pids.isEmpty {
                removedName = removedName ?? pendingApps[index].name
                removedSingleApp = removedSingleApp || (currentSingleAppPID == pid)
                pendingApps.remove(at: index)
            } else if currentSingleAppPID == pid {
                phase = .single(pid: pendingApps[index].pid, upgradingToBatch: isUpgradingToBatch)
            }
        }
        return (removedName, removedSingleApp)
    }

    private func cancelActiveSingleAppPrompt(exitingPID: Int32) {
        Logfile.appXPC.notice(
            """
            [Auth] Pending process (PID: \(exitingPID, privacy: .public)) exited or terminated while \
            single app prompt was active. Cancelling LAContext immediately.
            """
        )
        singleAppWatchdogTask?.cancel()
        singleAppWatchdogTask = nil
        phase = .idle
        dependencies.cancelAuth()
    }

    private func resetBatchQueueOnEmpty() {
        if isAuthenticatingBatch {
            Logfile.appXPC.info("[Auth] All batch processes exited. Cancelling active authentication.")
            phase = .idle
            dependencies.cancelAuth()
        }
        stopCountdownTimer()
        pendingDebounceTask?.cancel()
        pendingDebounceTask = nil
        batchReAuthTask?.cancel()
        batchReAuthTask = nil
        activeBatchSessionID = nil
        dependencies.hideBatchWindow()
    }

    private func pruneExpiredGracePeriodEntries() {
        let timeoutMinutes = LockES.shared.autoLockTimeoutMinutes
        if timeoutMinutes == 0 {
            self.lastAuthTimestampsByPath.removeAll()
            return
        }
        guard timeoutMinutes > 0 else { return }
        let cutoff = Date().addingTimeInterval(-Double(timeoutMinutes * 60))
        self.lastAuthTimestampsByPath = self.lastAuthTimestampsByPath.filter { $0.value > cutoff }
    }

    private func checkGracePeriod(name: String, path: String, pid: Int32) -> Bool {
        pruneExpiredGracePeriodEntries()
        let timeoutMinutes = LockES.shared.autoLockTimeoutMinutes
        if timeoutMinutes > 0, let lastAuth = self.lastAuthTimestampsByPath[path] {
            let elapsed = Date().timeIntervalSince(lastAuth)
            if elapsed < Double(timeoutMinutes * 60) {
                Logfile.appXPC.info(
                    "[Auth] Grace period active (\(Int(elapsed))s) for \(name, privacy: .public). Auto-approving."
                )
                self.dependencies.processPendingApps([pid], [], AuthDecisionReason.userApprove.rawValue)
                return true
            }
        } else if timeoutMinutes == -1, self.lastAuthTimestampsByPath[path] != nil {
            Logfile.appXPC.info(
                "[Auth] Grace period active (Sleep) for \(name, privacy: .public). Auto-approving."
            )
            self.dependencies.processPendingApps([pid], [], AuthDecisionReason.userApprove.rawValue)
            return true
        }
        return false
    }

    func addPendingAuth(name: String, path: String, cdhash: String, pid: Int32) {
        guard !checkGracePeriod(name: name, path: path, pid: pid) else { return }
        guard !(pid != 0 && activeBatchApps.contains(where: { $0.pids.contains(pid) })) else {
            Logfile.appXPC.debug("[Auth] Ignoring duplicate PID \(pid, privacy: .public) already in active batch.")
            return
        }

        upsertPendingApp(name: name, path: path, cdhash: cdhash, pid: pid)
        dispatchPendingAuthState(name: name, pid: pid)
    }

    private func upsertPendingApp(name: String, path: String, cdhash: String, pid: Int32) {
        if let idx = pendingApps.firstIndex(where: { (pid != 0 && $0.pids.contains(pid)) || $0.path == path }) {
            if pid != 0 && !pendingApps[idx].pids.contains(pid) {
                pendingApps[idx].pids.append(pid)
                Logfile.appXPC.debug(
                    """
                    [Auth] Merged PID \(pid, privacy: .public) into existing pending app \
                    (\(name, privacy: .public), total PIDs: \(self.pendingApps[idx].pids.count))
                    """
                )
            }
            return
        }

        pendingApps.append(PendingAppItem(name: name, path: path, cdhash: cdhash, pid: pid, isSelected: true))
        Logfile.appXPC.debug(
            "[Auth] Added PID \(pid, privacy: .public) (\(name, privacy: .public)) to queue (\(self.pendingApps.count))"
        )

        let showNotifications = dependencies.userDefaults.object(forKey: "showBlockedNotifications") as? Bool ?? true
        if showNotifications {
            dependencies.sendBlockedNotification(name)
        }
    }

    private func dispatchPendingAuthState(name: String, pid: Int32) {
        if dependencies.isBatchWindowVisible() {
            startOrResetCountdownTimer()
            return
        }

        if isAuthenticatingBatch {
            Logfile.appXPC.notice(
                """
                [Auth] New app \(name, privacy: .public) (PID \(pid, privacy: .public)) arrived \
                during batch auth. Adding to batch and re-authenticating...
                """
            )
            phase = .batch(restartingWithNewApps: true)
            dependencies.cancelAuth()
            return
        }

        if isAuthenticatingSingleApp {
            if pendingApps.count >= 2 {
                phase = .single(pid: nil, upgradingToBatch: true)
                pendingDebounceTask?.cancel()
                pendingDebounceTask = nil
                singleAppWatchdogTask?.cancel()
                singleAppWatchdogTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    try? await self.dependencies.sleep(.seconds(2))
                    guard !Task.isCancelled, self.isUpgradingToBatch else { return }
                    Logfile.appXPC.error(
                        "[Auth] Batch upgrade LAContext did not resume in time. Forcing transition to batch."
                    )
                    self.phase = .idle
                    self.singleAppWatchdogTask = nil
                    if !self.pendingApps.isEmpty {
                        self.processIncomingQueue()
                    }
                }
                dependencies.cancelAuth()
            }
            return
        }

        pendingDebounceTask?.cancel()
        pendingDebounceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await self.dependencies.sleep(.milliseconds(250))
            guard !Task.isCancelled else { return }
            self.processIncomingQueue()
        }
    }
}
