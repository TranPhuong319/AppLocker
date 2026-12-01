//
//  LaunchBootstrapTerminationTests.swift
//  AppLockerTests
//
//  Created by Doe Phương on 30/11/26.
//

import Darwin
import Foundation
import os
import Testing

@Suite("Launch Bootstrap Termination Fallback Tests")
struct LaunchBootstrapTerminationTests {
    private func spawnReapedProcess(
        executablePath: String,
        arguments: [String],
        standardOutput: Pipe? = nil
    ) throws -> (process: Process, exited: OSAllocatedUnfairLock<Bool>) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        if let standardOutput {
            proc.standardOutput = standardOutput
        }

        let exited = OSAllocatedUnfairLock(initialState: false)
        proc.terminationHandler = { _ in exited.withLock { $0 = true } }
        try proc.run()
        try? standardOutput?.fileHandleForWriting.close()
        return (proc, exited)
    }

    private func waitForExit(_ exited: OSAllocatedUnfairLock<Bool>) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !exited.withLock({ $0 }) && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return exited.withLock { $0 }
    }

    @Test("terminateWithFallback exits cleanly on real SIGTERM without SIGKILL")
    func terminateWithFallbackExitsCleanlyOnTerm() async throws {
        let (proc, exited) = try spawnReapedProcess(
            executablePath: "/bin/sleep",
            arguments: ["30"]
        )
        let pid = proc.processIdentifier
        defer { Darwin.kill(pid, SIGKILL) }

        let outcome = await LaunchBootstrapPolicy.terminateWithFallback(
            pids: [pid],
            termAttempts: 25,
            killAttempts: 5,
            pollInterval: .milliseconds(20)
        )

        #expect(await waitForExit(exited) == true)
        #expect(outcome == TerminationOutcome(timedOutTermPIDs: [], remainingAfterKillPIDs: []))
        #expect(proc.terminationReason == .uncaughtSignal)
        #expect(proc.terminationStatus == SIGTERM)
    }

    @Test("terminateWithFallback escalates to real SIGKILL when process traps SIGTERM")
    func terminateWithFallbackEscalatesToKillAfterTimeout() async throws {
        let readyPipe = Pipe()
        let (proc, exited) = try spawnReapedProcess(
            executablePath: "/bin/sh",
            arguments: ["-c", "trap '' TERM; echo READY; exec /bin/sleep 30"],
            standardOutput: readyPipe
        )
        let pid = proc.processIdentifier
        defer { Darwin.kill(pid, SIGKILL) }

        let readyData = readyPipe.fileHandleForReading.readData(ofLength: 6)
        #expect(String(data: readyData, encoding: .utf8)?.contains("READY") == true)

        let outcome = await LaunchBootstrapPolicy.terminateWithFallback(
            pids: [pid],
            termAttempts: 3,
            killAttempts: 25,
            pollInterval: .milliseconds(20)
        )

        #expect(await waitForExit(exited) == true)
        #expect(outcome == TerminationOutcome(timedOutTermPIDs: [pid], remainingAfterKillPIDs: []))
        #expect(proc.terminationReason == .uncaughtSignal)
        #expect(proc.terminationStatus == SIGKILL)
    }

    @Test("terminateWithFallback skips real PID that already exited")
    func terminateWithFallbackSkipsAlreadyExitedPID() async throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try proc.run()
        proc.waitUntilExit()

        let outcome = await LaunchBootstrapPolicy.terminateWithFallback(
            pids: [proc.processIdentifier],
            termAttempts: 3,
            killAttempts: 3,
            pollInterval: .milliseconds(10)
        )

        #expect(outcome == TerminationOutcome(timedOutTermPIDs: [], remainingAfterKillPIDs: []))
    }

    @Test("terminateWithFallback reports remaining PIDs if still alive after SIGKILL")
    func terminateWithFallbackReportsRemainingIfStillAliveAfterKill() async {
        let probe = TerminationProbeState(alivePIDs: [9166])
        let outcome = await LaunchBootstrapPolicy.terminateWithFallback(
            pids: [9166],
            termAttempts: 2,
            killAttempts: 2,
            hooks: probe.makeUnkillableHooks()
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

    func makeUnkillableHooks() -> ProcessTerminationHooks {
        ProcessTerminationHooks(
            sendTerm: { [self] pid in
                lock.withLock { $0.termCalls.append(pid) }
            },
            sendKill: { [self] pid in
                lock.withLock { $0.killCalls.append(pid) }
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
