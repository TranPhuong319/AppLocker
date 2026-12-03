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
    @MainActor
    private func makeTestCoordinator() -> AuthCoordinator {
        let coordinator = AuthCoordinator()
        coordinator.dependencies.isBatchWindowVisible = { false }
        coordinator.dependencies.showBatchWindow = {}
        coordinator.dependencies.hideBatchWindow = {}
        coordinator.dependencies.sendBlockedNotification = { _ in }
        coordinator.dependencies.cancelAuth = {}
        coordinator.dependencies.refreshWatchdog = { _ in }
        coordinator.dependencies.processPendingApps = { _, _, _ in }
        coordinator.dependencies.sleep = {
            if $0 < .seconds(1) { await Task.yield() } else { try await Task.sleep(for: $0) }
        }
        return coordinator
    }

    private func waitAsync(condition: @Sendable () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await condition()) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("#1 updateCDHashIfNeeded resolves enclosing .app bundle path from executable path")
    @MainActor
    func updateCDHashResolvesEnclosingAppBundle() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppLockerCDHashHeal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "com.TranPhuong319.CDHashHeal.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ConfigStore(baseDirectoryURL: tempDir, userDefaults: defaults, uid: 501)
        let lockES = LockES(configStore: store)
        let bundlePath = "/Applications/Demo.app"
        lockES.lockedApps[bundlePath] = LockedAppConfig(
            bundleID: "com.demo.app", path: bundlePath, name: "Demo", cdhash: "aaaa"
        )

        lockES.updateCDHashIfNeeded(for: "/Applications/Demo.app/Contents/MacOS/Demo", cdhash: "DDDD9999")
        #expect(lockES.lockedApps[bundlePath]?.cdhash == "dddd9999")
        #expect(store.load().apps[bundlePath]?.cdhash == "dddd9999")
    }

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
        try await waitAsync { sink1.blockedExecEvents.count == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(sink1.blockedExecEvents.map(\.pid) == [livePID])

        let sink2 = MockESXPCNotificationSink()
        let conn2 = EndpointSecurityTestSupport.makeClientConnection(endpoint: listener.endpoint, sink: sink2)
        defer { conn2.invalidate() }
        let proxy2 = try #require(conn2.remoteObjectProxy as? ESAppProtocol)
        #expect(EndpointSecurityTestSupport.callAllowConfigAccess(proxy: proxy2, pid: getpid()) == true)

        conn1.invalidate()
        try await Task.sleep(for: .milliseconds(50))
        #expect(manager.processIDLock.withLock { manager.authenticatedMainAppPID } == getpid())
        #expect(EndpointSecurityTestSupport.callAllowConfigAccess(proxy: proxy2, pid: getpid()) == true)
    }

    @Test("#2 AuthCoordinator merges multiple PIDs for same app path")
    @MainActor
    func authCoordinatorMergesSamePathPids() async throws {
        let coordinator = makeTestCoordinator()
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
        let coordinator = makeTestCoordinator()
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

    @Test("#8 AppState.checkMissingStatus enforces 5s grace period and clears when recovered")
    @MainActor
    func missingStatusGracePeriodAndRecovery() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppLockerMissing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ConfigStore(baseDirectoryURL: tempDir, userDefaults: .standard, uid: 501)
        let state = AppState(manager: LockES(configStore: store), isMock: true, installedAppsProvider: { [] })
        let missingPath = "/Applications/Vanished.app"
        let startTime = Date(timeIntervalSince1970: 10_000)

        let first = state.checkMissingStatus(path: missingPath, isHidden: false, now: startTime, fileExists: false)
        #expect(!first.isConfirmed && first.isPending)
        let early = state.checkMissingStatus(
            path: missingPath, isHidden: false, now: startTime.addingTimeInterval(4.9), fileExists: false
        )
        #expect(!early.isConfirmed && early.isPending)
        let expired = state.checkMissingStatus(
            path: missingPath, isHidden: false, now: startTime.addingTimeInterval(5.0), fileExists: false
        )
        #expect(expired.isConfirmed && !expired.isPending)
        let recovered = state.checkMissingStatus(
            path: missingPath, isHidden: false, now: startTime.addingTimeInterval(6.0), fileExists: true
        )
        #expect(!recovered.isConfirmed && !recovered.isPending)
        #expect(state.missingAppTimestamps[missingPath] == nil)
    }

    @Test("#8/#11 AppState.hideMissingApps clears missing timestamps and AppLogEntry shares formatter")
    @MainActor
    func hideMissingAppsAndSharedTimestampFormatter() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppLockerHideMissing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ConfigStore(baseDirectoryURL: tempDir, userDefaults: .standard, uid: 501)
        let manager = LockES(configStore: store)
        let missingPath = "/Applications/MissingApp.app"
        manager.lockedApps[missingPath] = LockedAppConfig(
            bundleID: "com.test.missing", path: missingPath, name: "MissingApp", cdhash: "aa"
        )
        let state = AppState(manager: manager, isMock: true, installedAppsProvider: { [] })
        state.missingAppTimestamps[missingPath] = Date()
        state.showingMissingAppsSheet = true

        state.hideMissingApps(for: [missingPath])
        #expect(state.showingMissingAppsSheet == false)
        #expect(state.missingAppTimestamps[missingPath] == nil)
        #expect(manager.lockedApps[missingPath]?.isHidden == true)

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
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppLockerFailSave-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "com.TranPhuong319.FailSave.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ConfigStore(baseDirectoryURL: tempDir, userDefaults: defaults, uid: 501)
        let lockES = LockES(configStore: store)
        #expect(store.save(apps: [:], isDisabled: false) == true)

        try FileManager.default.removeItem(at: store.configURL)
        try FileManager.default.createDirectory(at: store.configURL, withIntermediateDirectories: true)

        lockES.setProtectionDisabled(true)
        #expect(lockES.isProtectionDisabled == false)
        lockES.setAllowIncomingCalls(true)
        #expect(lockES.allowIncomingCalls == false)
        lockES.setAutoLockTimeoutMinutes(15)
        #expect(lockES.autoLockTimeoutMinutes == 0)
    }

    @Test("#10 isMainAppAuditToken rejects recycled PID when lastKnownMainAppPIDVersion mismatches")
    func isMainAppAuditTokenRejectsPidVersionMismatch() {
        let manager = ESManager(isTesting: true)
        let mainPID: pid_t = 3096
        let validToken = EndpointSecurityTestSupport.makeSyntheticAuditToken(pid: mainPID, pidversion: 100)
        var recycledToken = validToken
        recycledToken.val.7 = 101

        manager.processIDLock.withLock {
            manager.lastKnownMainAppPID = mainPID
            manager.lastKnownMainAppPIDVersion = 100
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
