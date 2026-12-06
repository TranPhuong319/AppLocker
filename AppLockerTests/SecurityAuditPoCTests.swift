//
//  SecurityAuditPoCTests.swift
//  AppLockerTests
//
//  Created by Security Audit on 2/12/26.
//

import Darwin
import EndpointSecurity
import Foundation
import notify
import os
import Testing

@Suite("Security Audit PoC & Regression Tests", .serialized)
struct SecurityAuditPoCTests {

    @Test("PoC 1A: Hardlink, AUTH_CREATE, AUTH_SETFLAGS, and AUTH_RENAME gaps on protected paths are blocked")
    func poc1HardlinkCreateAndRenameTamperBlocked() {
        let manager = ESManager(isTesting: true)
        let untrustedPID: pid_t = 91_001
        let untrustedToken = EndpointSecurityTestSupport.makeSyntheticAuditToken(
            pid: untrustedPID, pidversion: 1, uid: 501
        )

        let vectors: [FileAuthEventContext] = [
            FileAuthEventContext(
                eventType: ES_EVENT_TYPE_AUTH_LINK,
                processPID: untrustedPID,
                processAuditToken: untrustedToken,
                primaryPath: "/tmp/evil_link.plist",
                secondaryPath: "/Users/Shared/AppLocker/501/config.plist"
            ),
            FileAuthEventContext(
                eventType: ES_EVENT_TYPE_AUTH_RENAME,
                processPID: untrustedPID,
                processAuditToken: untrustedToken,
                primaryPath: "/tmp/evil_dir",
                isRenameToNewPath: true,
                renameNewDir: "/Users/Shared",
                renameNewFilename: "AppLocker"
            ),
            FileAuthEventContext(
                eventType: ES_EVENT_TYPE_AUTH_CREATE,
                processPID: untrustedPID,
                processAuditToken: untrustedToken,
                primaryPath: "/Users/Shared/AppLocker/501/config.plist"
            ),
            FileAuthEventContext(
                eventType: ES_EVENT_TYPE_AUTH_SETFLAGS,
                processPID: untrustedPID,
                processAuditToken: untrustedToken,
                primaryPath: "/Users/Shared/AppLocker/501/config.plist"
            )
        ]

        #expect(ESTamper.subscribedEvents.contains(ES_EVENT_TYPE_AUTH_CREATE))
        #expect(ESTamper.subscribedEvents.contains(ES_EVENT_TYPE_AUTH_SETFLAGS))
        for vector in vectors {
            let (valve, resp) = EndpointSecurityTestSupport.makeTestValve(eventType: vector.eventType)
            manager.evaluateFileAuth(context: vector, valve: valve)
            #expect(resp.lastResult == ES_AUTH_RESULT_DENY)
            #expect(resp.lastCache == false)
        }
    }

    @Test("PoC 1B: Symlinked config.plist/UID directory is rejected and ConfigStore enforces 0o1777/0o755")
    func poc1SymlinkConfigAndDirectoryPermissionsBlocked() throws {
        let envDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppLockerSecPoC1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: envDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: envDir) }

        // 1D. UserConfig.load / loadAll must reject symlinked config.plist and symlinked UID directories
        let evilPlist = envDir.appendingPathComponent("evil.plist")
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let evilData = try encoder.encode(UserConfig(isDisabled: true, apps: []))
        try evilData.write(to: evilPlist)

        let baseDir = envDir.appendingPathComponent("SharedAppLocker", isDirectory: true)
        let uid501Dir = baseDir.appendingPathComponent("501", isDirectory: true)
        try FileManager.default.createDirectory(at: uid501Dir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: uid501Dir.appendingPathComponent("config.plist"),
            withDestinationURL: evilPlist
        )
        #expect(UserConfig.load(for: 501, baseDirectoryURL: baseDir) == nil)
        #expect(UserConfig.loadAll(baseDirectoryURL: baseDir)[501] == nil)

        // 1E. ConfigStore must enforce sticky bit (0o1777) on base and 0o755 on per-UID folder
        let storeBase = envDir.appendingPathComponent("StoreBase", isDirectory: true)
        let suiteName = "com.TranPhuong319.SecPoC1.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ConfigStore(baseDirectoryURL: storeBase, userDefaults: defaults, uid: 501)
        let basePerms = try FileManager.default.attributesOfItem(atPath: store.baseDirectoryURL.path)[.posixPermissions]
            as? Int
        let userPerms = try FileManager.default.attributesOfItem(atPath: store.userDirectoryURL.path)[.posixPermissions]
            as? Int
        #expect(basePerms == 0o1777)
        #expect(userPerms == 0o755)
    }

    @Test("PoC 1F: Pre-seeded UID directory not owned by named UID is rejected by UserConfig and ESManager")
    @MainActor
    func poc1ForeignOwnedUidDirectoryRejected() throws {
        let envDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppLockerSecPoC1F-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: envDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: envDir) }

        let currentUID = getuid()
        let victimUID: uid_t = (currentUID == 502) ? 501 : 502
        let victimDir = envDir.appendingPathComponent(String(victimUID), isDirectory: true)
        try FileManager.default.createDirectory(at: victimDir, withIntermediateDirectories: true)

        let attackerApp = LockedAppConfig(
            bundleID: "com.apple.Safari",
            path: "/Applications/Safari.app",
            name: "Safari",
            cdhash: "11223344556677889900aabbccddeeff00112233"
        )
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let attackerData = try encoder.encode(UserConfig(isDisabled: false, apps: [attackerApp]))
        try attackerData.write(to: victimDir.appendingPathComponent("config.plist"), options: .atomic)

        let legacyAttackerPlist = envDir.appendingPathComponent("config.plist")
        try attackerData.write(to: legacyAttackerPlist, options: .atomic)
        #expect(
            UserConfig.readRegularNonSymlinkData(
                at: legacyAttackerPlist,
                allowedFileOwnerUIDs: [victimUID, 0]
            ) == nil
        )
        #expect(UserConfig.load(for: victimUID, baseDirectoryURL: envDir) == nil)
        #expect(UserConfig.loadAll(baseDirectoryURL: envDir)[victimUID] == nil)

        let manager = ESManager(isTesting: true, baseConfigDirectoryURL: envDir)
        manager.loadInitialConfigSync()
        let loadedVictimRules = manager.stateLock.withLock { manager.lockedBundleIDs[victimUID] }
        #expect(loadedVictimRules == nil)
    }

    @Test("PoC 2: Cross-UID XPC fallback leakage and processPendingApps IDOR are blocked")
    func poc2CrossUidXpcLeakageAndProcessControlBlocked() throws {
        let (childB, tempDirB) = try EndpointSecurityTestSupport.spawnTemporarySleepProcess()
        let pidB = childB.processIdentifier
        defer {
            kill(pidB, SIGKILL)
            kill(pidB, SIGCONT)
            childB.waitUntilExit()
            try? FileManager.default.removeItem(at: tempDirB)
        }

        let tokenB = try #require(ESManager.auditToken(for: pidB))
        kill(pidB, SIGSTOP)

        let manager = ESManager(isTesting: true)
        manager.connectionRequirementOverride = try EndpointSecurityTestSupport.selfDesignatedRequirement()
        let listener = NSXPCListener.anonymous()
        listener.delegate = manager
        listener.resume()
        defer { listener.invalidate() }

        let uidA = getuid()
        let uidB: uid_t = (uidA == 502) ? 501 : 502

        let sinkA = MockESXPCNotificationSink()
        let connA = EndpointSecurityTestSupport.makeClientConnection(endpoint: listener.endpoint, sink: sinkA)
        defer { connA.invalidate() }
        let proxyA = try #require(connA.remoteObjectProxy as? ESAppProtocol)
        #expect(EndpointSecurityTestSupport.callAllowConfigAccess(proxy: proxyA, pid: getpid()) == true)

        let noteB = ESManager.BlockedNotification(
            name: "VictimApp",
            path: "/Applications/VictimApp.app/Contents/MacOS/VictimApp",
            cdhash: "abcd",
            parentPid: 1,
            uid: uidB,
            signingID: "com.victim.app",
            targetPid: pidB
        )
        manager.markPendingVerification(pid: pidB, token: tokenB, notification: noteB)

        // 2A. pickAppConnection(forUID: uidB) must NOT fall back to uidA's connection
        #expect(manager.pickAppConnection(forUID: uidB) == nil)

        // 2B. uidA must NOT be able to approve/consume uidB's pending process over XPC
        let approved = EndpointSecurityTestSupport.callProcessPendingApps(proxy: proxyA, approved: [pidB], rejected: [])
        #expect(approved == false)
        #expect(manager.isPendingVerification(pid: pidB) == true)
    }

    @Test("PoC 3: Unprivileged Darwin notification state spoof cannot bypass locked FaceTime")
    func poc3TelephonyDarwinNotificationSpoofBlocked() throws {
        let envDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppLockerSecPoC3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: envDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: envDir) }

        let faceTimeExec = "/System/Applications/FaceTime.app/Contents/MacOS/FaceTime"
        try #require(FileManager.default.fileExists(atPath: faceTimeExec))

        var notifyToken: Int32 = 0
        let regStatus = notify_register_check("com.apple.sharing.activity-level-changed", &notifyToken)
        try #require(regStatus == NOTIFY_STATUS_OK)
        var originalState: UInt64 = 0
        _ = notify_get_state(notifyToken, &originalState)
        defer {
            _ = notify_set_state(notifyToken, originalState)
            notify_cancel(notifyToken)
        }

        // Unprivileged attacker sets sharing activity-level state to 14 (PhoneCall)
        let spoofStatus = notify_set_state(notifyToken, 14)
        try #require(spoofStatus == NOTIFY_STATUS_OK)

        let uid = getuid()
        let userDir = envDir.appendingPathComponent(String(uid), isDirectory: true)
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)

        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let ftConfig = LockedAppConfig(
            bundleID: "com.apple.FaceTime",
            path: "/System/Applications/FaceTime.app",
            name: "FaceTime"
        )
        // Default UserConfig (allowIncomingCalls = nil) must fail closed
        let defaultPlist = try encoder.encode(UserConfig(isDisabled: false, apps: [ftConfig]))
        try defaultPlist.write(to: userDir.appendingPathComponent("config.plist"))

        let manager = ESManager(isTesting: true, baseConfigDirectoryURL: envDir)
        manager.loadInitialConfigSync()
        #expect(
            manager.isAllowedIncomingCall(
                signingID: "com.apple.FaceTime",
                path: faceTimeExec,
                uid: uid
            ) == false
        )

        // Even with allowIncomingCalls explicitly enabled, direct Darwin notifyd state 14 without XPC must fail
        let optInPlist = try encoder.encode(
            UserConfig(isDisabled: false, apps: [ftConfig], allowIncomingCalls: true)
        )
        try optInPlist.write(to: userDir.appendingPathComponent("config.plist"))
        manager.loadInitialConfigSync()
        #expect(
            manager.isAllowedIncomingCall(
                signingID: "com.apple.FaceTime",
                path: faceTimeExec,
                uid: uid
            ) == false
        )
    }
}
