//
//  AuditFixesRegressionTests.swift
//  AppLockerTests
//
//  Created by Doe Phương on 30/11/26.
//

import Darwin
import Foundation
import LocalAuthentication
import os
import Testing

@Suite("Audit Fixes Regression Tests", .serialized)
struct AuditFixesRegressionTests {
    @Test("#2/#3 ESManager reconnect avoids dead/duplicate notifies and keeps same-PID auth")
    func reconnectAvoidsDeadDuplicatesAndSamePidInvalidation() async throws {
        let manager = ESManager(isTesting: true)
        manager.connectionRequirementOverride = try EndpointSecurityTestSupport.selfDesignatedRequirement()
        let listener = NSXPCListener.anonymous()
        listener.delegate = manager
        listener.resume()
        defer { listener.invalidate() }

        let token = try #require(ESManager.auditToken(for: getpid()))
        let uid = audit_token_to_euid(token)
        let exitedPID: pid_t = 61_001
        let livePID: pid_t = 61_002
        let exitedNote = ESManager.BlockedNotification(
            name: "Zalo", path: "/Applications/Zalo.app/Contents/MacOS/Zalo", cdhash: "aa",
            parentPid: 1, uid: uid, signingID: "com.vng.zalo", targetPid: exitedPID
        )
        let liveNote = ESManager.BlockedNotification(
            name: "Zalo", path: "/Applications/Zalo.app/Contents/MacOS/Zalo", cdhash: "aa",
            parentPid: 1, uid: uid, signingID: "com.vng.zalo", targetPid: livePID
        )

        manager.markPendingVerification(pid: exitedPID, token: token, notification: exitedNote)
        manager.sendBlockedNotificationToApp(notification: exitedNote)
        manager.markPendingVerification(pid: livePID, token: token, notification: liveNote)
        manager.sendBlockedNotificationToApp(notification: liveNote)
        manager.evaluateNotifyExit(context: ExitEventContext(
            exitingPID: exitedPID, exitingUID: uid, isMainApp: false, exitStat: 0
        ))

        let sink1 = MockESXPCNotificationSink()
        let conn1 = EndpointSecurityTestSupport.makeClientConnection(endpoint: listener.endpoint, sink: sink1)
        let proxy1 = try #require(conn1.remoteObjectProxy as? ESAppProtocol)
        #expect(EndpointSecurityTestSupport.callAllowConfigAccess(proxy: proxy1, pid: getpid()) == true)
        try await TestSupport.waitUntil { sink1.blockedExecEvents.count == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(sink1.blockedExecEvents.map(\.pid) == [livePID])

        let sink2 = MockESXPCNotificationSink()
        let conn2 = EndpointSecurityTestSupport.makeClientConnection(endpoint: listener.endpoint, sink: sink2)
        defer { conn2.invalidate() }
        let proxy2 = try #require(conn2.remoteObjectProxy as? ESAppProtocol)
        #expect(EndpointSecurityTestSupport.callAllowConfigAccess(proxy: proxy2, pid: getpid()) == true)

        conn1.invalidate()
        try await Task.sleep(for: .milliseconds(50))
        #expect(manager.processIDLock.withLock { manager.authenticatedMainAppsByUID[uid]?.pid } == getpid())
        #expect(EndpointSecurityTestSupport.callAllowConfigAccess(proxy: proxy2, pid: getpid()) == true)
    }

    @Test("#2 AuthCoordinator merges multiple PIDs for same app path")
    @MainActor
    func authCoordinatorMergesSamePathPids() async throws {
        let coordinator = TestSupport.makeAuthCoordinator()
        var cancelCount = 0
        coordinator.dependencies.cancelAuth = { cancelCount += 1 }

        let zaloPath = "/Applications/Zalo.app/Contents/MacOS/Zalo"
        coordinator.addPendingAuth(name: "Zalo", path: zaloPath, cdhash: "h_zalo", pid: 8001)
        let singleCont = await withCheckedContinuation { startCont in
            coordinator.dependencies.authenticate = { _ in
                try await withCheckedThrowingContinuation { authCont in startCont.resume(returning: authCont) }
            }
            coordinator.processIncomingQueue()
        }

        coordinator.addPendingAuth(name: "Zalo", path: zaloPath, cdhash: "h_zalo", pid: 8002)
        #expect(coordinator.pendingApps.count == 1)
        #expect(coordinator.pendingApps.first?.pids == [8001, 8002])

        coordinator.removePendingProcess(pid: 8001)
        #expect(cancelCount == 0)
        #expect(coordinator.pendingApps.first?.pids == [8002])

        let decision = await withCheckedContinuation { decCont in
            coordinator.dependencies.processPendingApps = { approved, _, _ in decCont.resume(returning: approved) }
            singleCont.resume(returning: true)
        }
        #expect(decision == [8002])
    }

    @Test("#4 Batch auto re-auth preserves deselected items and ignores empty queue")
    @MainActor
    func batchAutoReAuthPreservesDeselections() async throws {
        let coordinator = TestSupport.makeAuthCoordinator()
        coordinator.addPendingAuth(name: "Safari", path: "/Applications/Safari.app", cdhash: "h1", pid: 8101)
        coordinator.addPendingAuth(name: "Notes", path: "/System/Applications/Notes.app", cdhash: "h2", pid: 8102)
        coordinator.pendingApps[1].isSelected = false

        let batchCont = await withCheckedContinuation { startCont in
            coordinator.dependencies.authenticate = { _ in
                try await withCheckedThrowingContinuation { authCont in startCont.resume(returning: authCont) }
            }
            coordinator.handleAuthenticate()
        }
        coordinator.addPendingAuth(name: "Music", path: "/Applications/Music.app", cdhash: "h3", pid: 8103)

        let result: ([Int32], [Int32]) = await withCheckedContinuation { decCont in
            coordinator.dependencies.processPendingApps = { approved, rejected, _ in
                decCont.resume(returning: (approved, rejected))
            }
            coordinator.dependencies.authenticate = { _ in true }
            batchCont.resume(throwing: LAError(.appCancel))
        }
        #expect(result.0 == [8101, 8103])
        #expect(result.1 == [8102])

        var authCalledOnEmpty = false
        coordinator.dependencies.authenticate = { _ in authCalledOnEmpty = true; return true }
        coordinator.handleAuthenticate()
        #expect(authCalledOnEmpty == false)
    }

    @Test("Late single-auth completion after watchdog force-reject does not clobber active session")
    @MainActor
    func lateSingleAuthCompletionClobbersActiveSessionAndWatchdog() async {
        let coordinator = TestSupport.makeAuthCoordinator(shortSleepYields: false)
        var capturedContinuations: [CheckedContinuation<Bool, Error>] = []
        coordinator.dependencies.authenticate = { _ in
            try await withCheckedThrowingContinuation { capturedContinuations.append($0) }
        }

        coordinator.addPendingAuth(name: "AppA", path: "/Applications/AppA.app", cdhash: "a", pid: 8101)
        coordinator.processIncomingQueue()
        for _ in 0..<20 where coordinator.phase != .idle || capturedContinuations.isEmpty { await Task.yield() }
        #expect(capturedContinuations.count == 1 && coordinator.phase == .idle)

        coordinator.dependencies.sleep = { _ in try await Task.sleep(for: .seconds(60)) }
        coordinator.addPendingAuth(name: "AppB", path: "/Applications/AppB.app", cdhash: "b", pid: 8102)
        coordinator.processIncomingQueue()
        for _ in 0..<20 where capturedContinuations.count < 2 { await Task.yield() }
        #expect(coordinator.phase == .single(pid: 8102, upgradingToBatch: false))
        #expect(coordinator.authWatchdogTask != nil)

        capturedContinuations[0].resume(returning: false)
        for _ in 0..<10 { await Task.yield() }
        #expect(coordinator.phase == .single(pid: 8102, upgradingToBatch: false))
        #expect(coordinator.authWatchdogTask != nil)

        capturedContinuations[1].resume(returning: false)
        for _ in 0..<10 { await Task.yield() }
        coordinator.handleCancel()
    }

    @Test("Batch authenticate watchdog cancels stalled Touch ID prompt and rejects PIDs")
    @MainActor
    func batchAuthenticateWatchdogCancelsStalledBatchPrompt() async {
        let coordinator = TestSupport.makeAuthCoordinator(shortSleepYields: false)
        var authCont: CheckedContinuation<Bool, Error>?
        var rejectedPIDs: [Int32] = []
        var rejectionReason = ""
        coordinator.dependencies.authenticate = { _ in
            try await withCheckedThrowingContinuation { authCont = $0 }
        }
        coordinator.dependencies.processPendingApps = { _, rejected, reason in
            rejectedPIDs = rejected
            rejectionReason = reason
        }

        coordinator.addPendingAuth(name: "App1", path: "/Applications/App1.app", cdhash: "h1", pid: 8201)
        coordinator.addPendingAuth(name: "App2", path: "/Applications/App2.app", cdhash: "h2", pid: 8202)
        coordinator.handleAuthenticate()
        #expect(coordinator.phase == .batch(restartingWithNewApps: false))
        #expect(coordinator.authWatchdogTask != nil)

        for _ in 0..<25 where coordinator.phase != .idle { await Task.yield() }
        #expect(coordinator.phase == .idle)
        #expect(Set(rejectedPIDs) == [8201, 8202])
        #expect(rejectionReason == AuthDecisionReason.timeout.rawValue)

        authCont?.resume(returning: false)
        for _ in 0..<10 { await Task.yield() }
        #expect(coordinator.phase == .idle)
    }

    @Test("Stress: AuthCoordinator handles 50 rapid blocked execs + 25 interleaved exits without stuck state")
    @MainActor
    func authCoordinatorRapidBurstAndInterleavedExitStorm() async {
        let coordinator = TestSupport.makeAuthCoordinator(shortSleepYields: false)
        var batchVisible = false
        var decidedPIDs = Set<Int32>()
        coordinator.dependencies.isBatchWindowVisible = { batchVisible }
        coordinator.dependencies.showBatchWindow = { batchVisible = true }
        coordinator.dependencies.hideBatchWindow = { batchVisible = false }
        coordinator.dependencies.authenticate = { _ in true }
        coordinator.dependencies.processPendingApps = { approved, rejected, _ in
            decidedPIDs.formUnion(approved)
            decidedPIDs.formUnion(rejected)
        }

        for idx in 0..<50 {
            let pid = Int32(9000 + idx)
            coordinator.addPendingAuth(
                name: "App\(idx)", path: "/Applications/App\(idx).app", cdhash: "h\(idx)", pid: pid
            )
        }
        coordinator.processIncomingQueue()
        #expect(batchVisible == true && coordinator.pendingApps.count == 50)

        for idx in stride(from: 0, to: 50, by: 2) {
            coordinator.removePendingProcess(pid: Int32(9000 + idx))
        }
        #expect(coordinator.pendingApps.count == 25)

        coordinator.handleAuthenticate()
        for _ in 0..<20 where coordinator.phase != .idle { await Task.yield() }
        #expect(coordinator.phase == .idle)
        #expect(coordinator.pendingApps.isEmpty && coordinator.activeBatchApps.isEmpty)
        #expect(decidedPIDs.count == 25)
    }
}

extension AuditFixesRegressionTests {
    @Test("#6 loadInitialConfigSync precomputes lockedMainExecPaths")
    func loadInitialConfigSyncPrecomputesMainExecPaths() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppLockerPrecompute-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bundle = tempDir.appendingPathComponent("LockedApp.app")
        let macosDir = bundle.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macosDir, withIntermediateDirectories: true)
        let realExec = macosDir.appendingPathComponent("LockedApp")
        try "bin".write(to: realExec, atomically: true, encoding: .utf8)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>CFBundleExecutable</key><string>LockedApp</string>
        <key>CFBundleIdentifier</key><string>com.test.locked</string>
        </dict></plist>
        """
        try plist.write(to: bundle.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)

        let uid = getuid()
        let store = ConfigStore(baseDirectoryURL: tempDir, userDefaults: .standard, uid: uid)
        let cfg = LockedAppConfig(
            bundleID: "com.test.locked", path: bundle.path, execFile: "LockedApp", name: "LockedApp", cdhash: nil
        )
        #expect(store.save(apps: [bundle.path: cfg], isDisabled: false) == true)

        let manager = ESManager(isTesting: true, baseConfigDirectoryURL: tempDir)
        manager.loadInitialConfigSync()
        let normMainExec = normalizeFirmlinkPath(realExec.resolvingSymlinksInPath().path)
        #expect(manager.stateLock.withLock { manager.lockedMainExecPaths[uid]?.contains(normMainExec) == true })
        let zeroData = Data(repeating: 0, count: 20)
        #expect(manager.isProcessBlocked(
            path: realExec.path, cdhashData: zeroData, cdhashHex: "", signingID: "Other", uid: uid
        ) == true)
        #expect(manager.isProcessBlocked(
            path: bundle.appendingPathComponent("Contents/Helpers/Helper").path,
            cdhashData: zeroData, cdhashHex: "", signingID: "Other", uid: uid
        ) == false)
    }

    @Test("#8/#11 AppState.hideMissingApps clears missing timestamps and AppLogEntry shares formatter")
    @MainActor
    func hideMissingAppsAndSharedTimestampFormatter() throws {
        let env = try IsolatedStateEnv.make(prefix: "HideMissing")
        defer { env.cleanup() }

        let missingPath = "/Applications/MissingApp.app"
        env.manager.lockedApps[missingPath] = LockedAppConfig(
            bundleID: "com.test.missing", path: missingPath, name: "MissingApp", cdhash: "aa"
        )
        let state = AppState(manager: env.manager, isMock: true, installedAppsProvider: { [] })
        state.missingAppTimestamps[missingPath] = Date()
        state.showingMissingAppsSheet = true

        state.hideMissingApps(for: [missingPath])
        #expect(state.showingMissingAppsSheet == false)
        #expect(state.missingAppTimestamps[missingPath] == nil)
        #expect(env.manager.lockedApps[missingPath]?.isHidden == true)

        let entry = AppLogEntry(
            date: Date(timeIntervalSince1970: 1_700_000_000),
            subsystem: "com.TranPhuong319.AppLocker",
            category: "App",
            level: .info,
            message: "Test"
        )
        let formatted = entry.formatted(dateFormatter: AppLogEntry.sharedTimestampFormatter)
        #expect(formatted.contains("[App/App] INFO: Test"))
    }

    @Test("#9 LockES rolls back in-memory state when ConfigStore.save fails")
    @MainActor
    func lockESRollsBackWhenConfigStoreSaveFails() throws {
        let env = try IsolatedStateEnv.make(prefix: "FailSave")
        defer { env.cleanup() }

        #expect(env.configStore.save(apps: [:], isDisabled: false) == true)

        try FileManager.default.removeItem(at: env.configStore.configURL)
        try FileManager.default.createDirectory(at: env.configStore.configURL, withIntermediateDirectories: true)

        env.manager.setProtectionDisabled(true)
        #expect(env.manager.isProtectionDisabled == false)
        env.manager.setAllowIncomingCalls(true)
        #expect(env.manager.allowIncomingCalls == false)
        env.manager.setAutoLockTimeoutMinutes(15)
        #expect(env.manager.autoLockTimeoutMinutes == 0)
    }

    @Test("#10 isMainAppAuditToken rejects recycled PID when lastKnownMainAppsByUID version mismatches")
    func isMainAppAuditTokenRejectsPidVersionMismatch() {
        let manager = ESManager(isTesting: true)
        let mainPID: pid_t = 3096
        let validToken = EndpointSecurityTestSupport.makeSyntheticAuditToken(pid: mainPID, pidversion: 100)
        var recycledToken = validToken
        recycledToken.val.7 = 101

        let uid = audit_token_to_euid(validToken)
        manager.processIDLock.withLock {
            manager.lastKnownMainAppsByUID[uid] = (pid: mainPID, version: 100)
        }
        #expect(manager.isMainAppAuditToken(validToken) == true)
        #expect(manager.isMainAppAuditToken(recycledToken) == false)
    }

    @Test("Pending verification checks pidversion on lookup and removal to defeat PID reuse")
    func pendingVerificationChecksPidVersion() {
        let manager = ESManager(isTesting: true)
        let pid: pid_t = 42_001
        let tokenV1 = EndpointSecurityTestSupport.makeSyntheticAuditToken(pid: pid, pidversion: 10)
        let tokenV2 = EndpointSecurityTestSupport.makeSyntheticAuditToken(pid: pid, pidversion: 11)
        let note = ESManager.BlockedNotification(
            name: "Test", path: "/Applications/Test.app", cdhash: "ab",
            parentPid: 1, uid: 501, signingID: "com.test.app", targetPid: pid
        )

        manager.markPendingVerification(pid: pid, token: tokenV1, notification: note)
        #expect(manager.isPendingVerification(pid: pid, expectedToken: tokenV1) == true)
        #expect(manager.isPendingVerification(pid: pid, expectedToken: tokenV2) == false)
        #expect(manager.removePendingVerification(pid: pid, expectedToken: tokenV2) == false)
        #expect(manager.isPendingVerification(pid: pid, expectedToken: tokenV1) == true)
        #expect(manager.removePendingVerification(pid: pid, expectedToken: tokenV1) == true)
    }

    @Test("InstalledApp.resolveMetadata reads Info.plist when InfoPlist.strings is absent")
    func installedAppResolveMetadataReadsInfoPlistFallback() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppLockerMetaFallback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let appBundle = tempDir.appendingPathComponent("RawBinaryName.app", isDirectory: true)
        let contentsDir = appBundle.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>CFBundleDisplayName</key><string>Friendly Display Name</string>
        <key>CFBundleIdentifier</key><string>com.test.friendly</string>
        </dict></plist>
        """
        try plist.write(to: contentsDir.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)

        let resolved = InstalledApp.resolveMetadata(at: appBundle.path, fallback: "RawBinaryName")
        #expect(resolved.name == "Friendly Display Name")
        #expect(resolved.bundleID == "com.test.friendly")
    }
}
