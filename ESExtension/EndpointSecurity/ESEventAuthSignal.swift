//
//  ESEventAuthSignal.swift
//  ESExtension
//
//  Created by Doe Phương on 31/7/26.
//

import Darwin
import EndpointSecurity
import Foundation
import os

struct SignalEventContext: Sendable {
    let targetPID: pid_t
    let targetAuditToken: audit_token_t
    let senderPID: pid_t
    let senderAuditToken: audit_token_t?
    let senderExecutablePath: String?
    let senderResponsibleAuditToken: audit_token_t?
    let sig: Int32

    init(
        targetPID: pid_t,
        targetAuditToken: audit_token_t,
        senderPID: pid_t,
        senderAuditToken: audit_token_t? = nil,
        senderExecutablePath: String? = nil,
        senderResponsibleAuditToken: audit_token_t? = nil,
        sig: Int32
    ) {
        self.targetPID = targetPID
        self.targetAuditToken = targetAuditToken
        self.senderPID = senderPID
        self.senderAuditToken = senderAuditToken
        self.senderExecutablePath = senderExecutablePath
        self.senderResponsibleAuditToken = senderResponsibleAuditToken
        self.sig = sig
    }
}

extension ESManager {
    func handleAuthSignal(client: OpaquePointer, message: ESMessage, valve: ESSafetyValve) {
        let messagePtr = message.pointee
        let targetToken = messagePtr.event.signal.target.pointee.audit_token
        let targetPid = audit_token_to_pid(targetToken)
        let processPtr = messagePtr.process.pointee
        let senderPid = audit_token_to_pid(processPtr.audit_token)
        let sig = messagePtr.event.signal.sig

        let context = SignalEventContext(
            targetPID: targetPid,
            targetAuditToken: targetToken,
            senderPID: senderPid,
            senderAuditToken: processPtr.audit_token,
            senderExecutablePath: safePath(fromFilePointer: processPtr.executable),
            senderResponsibleAuditToken: processPtr.responsible_audit_token,
            sig: sig
        )
        evaluateAuthSignal(context: context, valve: valve)
    }

    func evaluateAuthSignal(context: SignalEventContext, valve: ESSafetyValve) {
        if evaluatePendingSignal(context: context, valve: valve) {
            return
        }

        if evaluateSelfDefenseSignal(context: context, valve: valve) {
            return
        }

        _ = valve.respond(ES_AUTH_RESULT_ALLOW, cache: false)
    }

    private func evaluatePendingSignal(context: SignalEventContext, valve: ESSafetyValve) -> Bool {
        let targetPid = context.targetPID
        let pendingEntry = pendingPIDLock.withLock {
            pendingVerificationProcesses[targetPid]
        }
        guard let expectedRecord = pendingEntry, context.sig == SIGCONT else {
            return false
        }

        let targetToken = context.targetAuditToken
        let expectedVersion = audit_token_to_pidversion(expectedRecord.token)
        let currentVersion = audit_token_to_pidversion(targetToken)

        // Strict Fail-Deny: If PID recycling or version mismatch detected, DENY immediately
        guard expectedVersion == currentVersion else {
            _ = valve.respond(ES_AUTH_RESULT_DENY, cache: false)
            Logfile.endpointSecurity.fault(
                """
                [AuthSignal] PID RECYCLING / VERSION MISMATCH for target PID \(targetPid, privacy: .public)! \
                Expected: \(expectedVersion, privacy: .public), target: \(currentVersion, privacy: .public). \
                Denied SIGCONT.
                """
            )
            return true
        }

        guard context.senderPID != getpid() else {
            return false
        }
        handleUnauthorizedSignal(
            context: context,
            targetAppName: expectedRecord.notification.name,
            valve: valve
        )
        return true
    }

    private func evaluateSelfDefenseSignal(context: SignalEventContext, valve: ESSafetyValve) -> Bool {
        #if DEBUG
        if isDebugTamperBypassed {
            return false
        }
        #endif

        let targetPid = context.targetPID
        let senderPid = context.senderPID
        let sig = context.sig

        let isMainApp = isMainAppTarget(targetPid: targetPid, targetToken: context.targetAuditToken)
        let isExtension = (targetPid == getpid())
        guard (isMainApp || isExtension) && sig != 0 else {
            return false
        }

        let isSelfSignaling = (senderPid == targetPid)
        let isExtensionSender = (senderPid == getpid())
        // Self-defense policy: only launchd (PID 1) is allowed for autonomous OS lifecycle signals;
        // block all non-zero signals except benign SIGCHLD/SIGCONT (covers SIGABRT, SIGSEGV, SIGUSR1, SIGTTIN, etc.)
        guard !isSelfSignaling && !isExtensionSender && senderPid != 1 else {
            return false
        }
        guard sig != SIGCHLD && sig != SIGCONT else {
            return false
        }

        #if DEBUG
        if isMainApp,
           let senderToken = context.senderAuditToken,
           CodeSignatureValidator.validate(
               auditToken: senderToken,
               requirement: CodeSignatureValidator.xcodeAppleRequirement,
               logFailure: false
           ) {
            Logfile.endpointSecurity.debug(
                """
                [AuthSignal] Allowing signal \(sig, privacy: .public) to AppLocker \
                from Apple-signed Xcode tool (PID: \(senderPid, privacy: .public))
                """
            )
            return false
        }
        #endif

        if isVerifiedAppLockerHandoverSignal(context: context, isMainApp: isMainApp) {
            return false
        }

        handleUnauthorizedSignal(
            context: context,
            targetAppName: isExtension ? "ESExtension" : "AppLocker",
            valve: valve
        )
        return true
    }

    private func isVerifiedAppLockerHandoverSignal(
        context: SignalEventContext,
        isMainApp: Bool
    ) -> Bool {
        guard isMainApp,
              context.sig == SIGTERM || context.sig == SIGKILL,
              let senderToken = context.senderAuditToken,
              CodeSignatureValidator.validate(
                  auditToken: senderToken,
                  requirement: CodeSignatureValidator.mainAppRequirement
              )
        else {
            return false
        }

        Logfile.endpointSecurity.debug(
            """
            [AuthSignal] Allowing signal \(context.sig, privacy: .public) to AppLocker \
            from verified AppLocker instance (PID: \(context.senderPID, privacy: .public))
            """
        )
        return true
    }

    private func handleUnauthorizedSignal(
        context: SignalEventContext,
        targetAppName: String,
        valve: ESSafetyValve
    ) {
        let targetPid = context.targetPID
        let senderPid = context.senderPID
        _ = valve.respond(ES_AUTH_RESULT_DENY, cache: false)
        let senderPath = context.senderExecutablePath
            ?? processPath(for: senderPid)
            ?? "PID \(senderPid)"

        let isLaunchMachinery = senderPath.hasSuffix("/launchservicesd") || senderPath.hasSuffix("/launchd")
        if isLaunchMachinery && context.sig == SIGCONT {
            Logfile.endpointSecurity.debug(
                """
                [AuthSignal] Denied launch machinery SIGCONT from \(senderPath, privacy: .public) \
                to pending PID \(targetPid, privacy: .public)
                """
            )
            return
        }

        let (senderDisplayName, responsiblePathArg) = resolveSenderInfo(
            senderPath: senderPath,
            responsibleAuditToken: context.senderResponsibleAuditToken
        )
        Logfile.endpointSecurity.warning(
            """
            [SecurityEvent:TamperBlocked] Target: \(targetAppName, privacy: .public) \
            (PID \(targetPid, privacy: .public)) | Sender: \(senderDisplayName, privacy: .public) \
            (PID \(senderPid, privacy: .public)) | SenderPath: \(senderPath, privacy: .public) \
            | ResponsiblePath: \(responsiblePathArg, privacy: .public)
            """
        )
    }
}
