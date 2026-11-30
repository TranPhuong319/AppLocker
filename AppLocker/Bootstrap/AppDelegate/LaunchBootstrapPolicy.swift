//
//  LaunchBootstrapPolicy.swift
//  AppLocker
//
//  Created by Doe Phương on 17/11/26.
//

import Darwin
import Foundation

enum SingleInstanceDecision: Equatable, Sendable {
    case proceed
    case terminateOtherManualInstances([Int32])
    case activateAndTerminateSelf(targetPID: Int32)
}

enum HandoverDecision: Equatable, Sendable {
    case terminateManualAndHandover
    case continueManual
}

struct ProcessTerminationHooks: Sendable {
    var sendTerm: @Sendable (Int32) -> Void = { pid in
        guard pid > 0 else { return }
        _ = Darwin.kill(pid, SIGTERM)
    }
    var sendKill: @Sendable (Int32) -> Void = { pid in
        guard pid > 0 else { return }
        _ = Darwin.kill(pid, SIGKILL)
    }
    var isAlive: @Sendable (Int32) -> Bool = { pid in
        pid > 0 && Darwin.kill(pid, 0) == 0
    }
    var sleep: @Sendable (Duration) async -> Void = { duration in
        try? await Task.sleep(for: duration)
    }
}

struct TerminationOutcome: Equatable, Sendable {
    let timedOutTermPIDs: [Int32]
    let remainingAfterKillPIDs: [Int32]
}

enum LaunchBootstrapPolicy {
    @MainActor
    static func resolveHandover(
        isAgentActive: () -> Bool,
        installAgent: () -> Void,
        kickstart: () async -> Bool,
        forceReRegister: () -> Bool
    ) async -> HandoverDecision {
        if !isAgentActive() {
            installAgent()
        }
        guard isAgentActive() else {
            return .continueManual
        }
        if await kickstart() {
            return .terminateManualAndHandover
        }
        // RunAtLoad = true already spawns the agent on register(); a second kickstart -k triggers 10s throttle.
        return forceReRegister() ? .terminateManualAndHandover : .continueManual
    }

    static func resolveSingleInstance(
        isLaunchedByLaunchd: Bool,
        currentPID: Int32,
        ignoringPID: Int32? = nil,
        runningPIDs: [Int32]
    ) -> SingleInstanceDecision {
        let otherPIDs = runningPIDs.filter { $0 != currentPID && $0 != ignoringPID }
        guard let firstOther = otherPIDs.first else {
            return .proceed
        }
        return isLaunchedByLaunchd
            ? .terminateOtherManualInstances(otherPIDs)
            : .activateAndTerminateSelf(targetPID: firstOther)
    }

    static func terminateWithFallback(
        pids: [Int32],
        termAttempts: Int = 15,
        killAttempts: Int = 5,
        pollInterval: Duration = .milliseconds(100),
        hooks: ProcessTerminationHooks = .init()
    ) async -> TerminationOutcome {
        var remaining = pids.filter { hooks.isAlive($0) }
        guard !remaining.isEmpty else {
            return TerminationOutcome(timedOutTermPIDs: [], remainingAfterKillPIDs: [])
        }

        for pid in remaining {
            hooks.sendTerm(pid)
        }

        remaining = await waitUntilExited(
            pids: remaining,
            maxAttempts: termAttempts,
            pollInterval: pollInterval,
            hooks: hooks
        )
        guard !remaining.isEmpty else {
            return TerminationOutcome(timedOutTermPIDs: [], remainingAfterKillPIDs: [])
        }

        let timedOutTerm = remaining
        for pid in timedOutTerm {
            hooks.sendKill(pid)
        }

        let stillAlive = await waitUntilExited(
            pids: timedOutTerm,
            maxAttempts: killAttempts,
            pollInterval: pollInterval,
            hooks: hooks
        )
        return TerminationOutcome(
            timedOutTermPIDs: timedOutTerm,
            remainingAfterKillPIDs: stillAlive
        )
    }

    private static func waitUntilExited(
        pids: [Int32],
        maxAttempts: Int,
        pollInterval: Duration,
        hooks: ProcessTerminationHooks
    ) async -> [Int32] {
        var remaining = pids
        for _ in 0..<maxAttempts {
            await hooks.sleep(pollInterval)
            remaining = remaining.filter { hooks.isAlive($0) }
            if remaining.isEmpty {
                break
            }
        }
        return remaining
    }
}
