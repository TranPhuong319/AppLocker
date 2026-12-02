//
//  ESManager+Auth.swift
//  ESExtension
//
//  Created by Doe Phương on 9/1/26.
//

import Darwin
import Foundation
import os

extension ESManager {
    func isCurrentConnectionAuthenticated() -> Bool {
        currentAuthenticatedCallerUID() != nil
    }

    func currentAuthenticatedCallerUID() -> uid_t? {
        guard let connection = NSXPCConnection.current() else { return nil }
        let connID = ObjectIdentifier(connection)

        let isKnown = xpcConnectionLock.withLock { authenticatedConnections.contains(connID) }
        guard isKnown else { return nil }

        let token = connection.auditToken
        let callerPID = audit_token_to_pid(token)
        let callerPIDVersion = audit_token_to_pidversion(token)
        let callerUID = audit_token_to_euid(token)

        let isValid = processIDLock.withLock { () -> Bool in
            if let expectedPID = self.authenticatedMainAppPID, callerPID == expectedPID {
                guard let expectedVersion = self.authenticatedMainAppPIDVersion else { return false }
                return callerPIDVersion == expectedVersion
            }
            if let entry = self.authenticatedMainAppsByUID[callerUID] {
                return callerPID == entry.pid && callerPIDVersion == entry.version
            }
            return false
        }
        return isValid ? callerUID : nil
    }

    func isMainAppTarget(targetPid: pid_t, targetToken: audit_token_t) -> Bool {
        let targetUID = audit_token_to_euid(targetToken)
        let currentVersion = audit_token_to_pidversion(targetToken)
        return processIDLock.withLock {
            if let authPID = self.authenticatedMainAppPID, targetPid == authPID {
                return self.authenticatedMainAppPIDVersion.map { $0 == currentVersion } ?? true
            }
            if let entry = self.authenticatedMainAppsByUID[targetUID], targetPid == entry.pid {
                return entry.version == currentVersion
            }
            return false
        }
    }
}

extension ESManager: ESAppProtocol {

    public func processPendingApps(
        approvedPIDs: [Int32],
        rejectedPIDs: [Int32],
        rejectionReason: String,
        withReply reply: @escaping (Bool) -> Void
    ) {
        guard let callerUID = currentAuthenticatedCallerUID() else {
            Logfile.esSecurity.error("[Auth] processPendingApps rejected: Connection not authenticated")
            reply(false)
            return
        }

        Logfile.esSecurity.debug(
            """
            [Auth] processPendingApps: Approved PIDs \(approvedPIDs, privacy: .public), \
            Rejected PIDs \(rejectedPIDs, privacy: .public), Reason: \(rejectionReason, privacy: .public)
            """
        )
        let result = processPendingBatch(
            approved: approvedPIDs,
            rejected: rejectedPIDs,
            rejectionReason: rejectionReason,
            callerUID: callerUID
        )
        reply(result)
    }

    public func updateIncomingCallRingingState(_ isRinging: Bool) {
        guard let callerUID = currentAuthenticatedCallerUID() else {
            Logfile.esSecurity.error("[Auth] updateIncomingCallRingingState rejected: Connection not authenticated")
            return
        }

        stateLock.withLock {
            self.incomingCallActiveByUID[callerUID] = isRinging
        }
        Logfile.esSecurity.notice(
            "[Auth] Incoming call ringing state updated to: \(isRinging, privacy: .public)"
        )
    }

    public func refreshPendingWatchdog(pids: [Int32]) {
        guard let callerUID = currentAuthenticatedCallerUID() else {
            Logfile.esSecurity.error("[Watchdog] refreshPendingWatchdog rejected: Connection not authenticated")
            return
        }

        let now = ContinuousClock.now
        pendingPIDLock.withLock {
            for rawPID in pids where rawPID > 0 {
                let pid = pid_t(rawPID)
                if var record = self.pendingVerificationProcesses[pid],
                   record.notification.uid == callerUID {
                    record.registeredAt = now
                    self.pendingVerificationProcesses[pid] = record
                    Logfile.endpointSecurity.notice(
                        "[Watchdog] Reset 75s kernel watchdog timer for PID \(pid, privacy: .public)"
                    )
                }
            }
        }
    }
}
