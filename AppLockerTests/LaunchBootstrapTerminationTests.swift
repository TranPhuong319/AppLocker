//
//  LaunchBootstrapTerminationTests.swift
//  AppLockerTests
//
//  Created by Doe Phương on 30/11/26.
//

import Foundation
import os
import Testing

@Suite("Launch Bootstrap Termination Fallback Tests")
struct LaunchBootstrapTerminationTests {
    @Test("terminateWithFallback exits cleanly on SIGTERM without SIGKILL")
    func terminateWithFallbackExitsCleanlyOnTerm() async {
        let probe = TerminationProbeState(alivePIDs: [9166])
        let outcome = await LaunchBootstrapPolicy.terminateWithFallback(
            pids: [9166],
            termAttempts: 5,
            killAttempts: 3,
            hooks: probe.makeHooks(killOnTerm: true, killOnKill: true)
        )

        let snap = probe.snapshot
        #expect(outcome == TerminationOutcome(timedOutTermPIDs: [], remainingAfterKillPIDs: []))
        #expect(snap.termCalls == [9166])
        #expect(snap.killCalls.isEmpty)
        #expect(snap.sleepCount == 1)
    }

    @Test("terminateWithFallback escalates to SIGKILL after SIGTERM timeout")
    func terminateWithFallbackEscalatesToKillAfterTimeout() async {
        let probe = TerminationProbeState(alivePIDs: [9166])
        let outcome = await LaunchBootstrapPolicy.terminateWithFallback(
            pids: [9166],
            termAttempts: 3,
            killAttempts: 3,
            hooks: probe.makeHooks(killOnTerm: false, killOnKill: true)
        )

        let snap = probe.snapshot
        #expect(outcome == TerminationOutcome(timedOutTermPIDs: [9166], remainingAfterKillPIDs: []))
        #expect(snap.termCalls == [9166])
        #expect(snap.killCalls == [9166])
        #expect(snap.sleepCount == 4)
    }

    @Test("terminateWithFallback skips PIDs that already exited")
    func terminateWithFallbackSkipsAlreadyExitedPID() async {
        let probe = TerminationProbeState(alivePIDs: [])
        let outcome = await LaunchBootstrapPolicy.terminateWithFallback(
            pids: [9166],
            termAttempts: 3,
            killAttempts: 3,
            hooks: probe.makeHooks(killOnTerm: true, killOnKill: true)
        )

        let snap = probe.snapshot
        #expect(outcome == TerminationOutcome(timedOutTermPIDs: [], remainingAfterKillPIDs: []))
        #expect(snap.termCalls.isEmpty)
        #expect(snap.killCalls.isEmpty)
        #expect(snap.sleepCount == 0)
    }

    @Test("terminateWithFallback reports remaining PIDs if still alive after SIGKILL")
    func terminateWithFallbackReportsRemainingIfStillAliveAfterKill() async {
        let probe = TerminationProbeState(alivePIDs: [9166])
        let outcome = await LaunchBootstrapPolicy.terminateWithFallback(
            pids: [9166],
            termAttempts: 2,
            killAttempts: 2,
            hooks: probe.makeHooks(killOnTerm: false, killOnKill: false)
        )

        let snap = probe.snapshot
        #expect(outcome == TerminationOutcome(timedOutTermPIDs: [9166], remainingAfterKillPIDs: [9166]))
        #expect(snap.termCalls == [9166])
        #expect(snap.killCalls == [9166])
        #expect(snap.sleepCount == 4)
    }
}

private final class TerminationProbeState: Sendable {
    struct Snapshot: Sendable {
        var alivePIDs: Set<Int32>
        var termCalls: [Int32] = []
        var killCalls: [Int32] = []
        var sleepCount = 0
    }

    private let lock: OSAllocatedUnfairLock<Snapshot>

    init(alivePIDs: Set<Int32>) {
        self.lock = OSAllocatedUnfairLock(initialState: Snapshot(alivePIDs: alivePIDs))
    }

    func makeHooks(killOnTerm: Bool, killOnKill: Bool) -> ProcessTerminationHooks {
        ProcessTerminationHooks(
            sendTerm: { [self] pid in
                lock.withLock { state in
                    state.termCalls.append(pid)
                    if killOnTerm {
                        state.alivePIDs.remove(pid)
                    }
                }
            },
            sendKill: { [self] pid in
                lock.withLock { state in
                    state.killCalls.append(pid)
                    if killOnKill {
                        state.alivePIDs.remove(pid)
                    }
                }
            },
            isAlive: { [self] pid in
                lock.withLock { $0.alivePIDs.contains(pid) }
            },
            sleep: { [self] _ in
                lock.withLock { $0.sleepCount += 1 }
            }
        )
    }

    var snapshot: Snapshot {
        lock.withLock { $0 }
    }
}
