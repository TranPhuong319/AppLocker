//
//  CodeSignatureAndCDHashTests.swift
//  AppLockerTests
//
//  Created by Doe Phương on 4/11/26.
//

import Darwin
import EndpointSecurity
import Foundation
import Testing

@Suite("Self-Signed Code Signature & CDHash Tests", .serialized)
struct CodeSignatureAndCDHashTests {

    private static let selfSignedCertSHA1 = "DE0CAD38FCD90BF4E60BD946A23C9C13DEA878F8"

    private func makeSignedSleepBinary(
        identifier: String,
        signIdentity: String
    ) throws -> (binaryURL: URL, tempDir: URL) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppLockerSigTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let binaryURL = tempDir.appendingPathComponent("sleep_sig_bin")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: binaryURL)

        let codesign = Process()
        codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        codesign.arguments = [
            "--force",
            "--sign", signIdentity,
            "--identifier", identifier,
            binaryURL.path
        ]
        try codesign.run()
        codesign.waitUntilExit()
        #expect(codesign.terminationStatus == 0)

        return (binaryURL, tempDir)
    }

    private func spawnAndFetchAuditToken(binaryURL: URL) throws -> (Process, audit_token_t) {
        let proc = Process()
        proc.executableURL = binaryURL
        proc.arguments = ["5"]
        try proc.run()

        let token = ESManager.auditToken(for: proc.processIdentifier)
        if token == nil {
            kill(proc.processIdentifier, SIGKILL)
            proc.waitUntilExit()
        }
        return (proc, try #require(token))
    }

    @Test("Binary signed with DE0CAD38... + com.TranPhuong319.AppLocker passes both requirements")
    func mainAppSignedBinaryPassesBothRequirements() throws {
        let (binaryURL, tempDir) = try makeSignedSleepBinary(
            identifier: "com.TranPhuong319.AppLocker",
            signIdentity: Self.selfSignedCertSHA1
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (proc, token) = try spawnAndFetchAuditToken(binaryURL: binaryURL)
        defer {
            kill(proc.processIdentifier, SIGKILL)
            proc.waitUntilExit()
        }

        let passesMainApp = CodeSignatureValidator.validate(
            auditToken: token,
            requirement: CodeSignatureValidator.mainAppRequirement
        )
        let passesProjectRoot = CodeSignatureValidator.validate(
            auditToken: token,
            requirement: CodeSignatureValidator.projectRootRequirement
        )

        #expect(passesMainApp == true)
        #expect(passesProjectRoot == true)
    }

    @Test("Binary signed with DE0CAD38... + com.TranPhuong319.Helper fails mainAppRequirement but passes projectRoot")
    func helperSignedBinaryFailsMainAppButPassesProjectRoot() throws {
        let (binaryURL, tempDir) = try makeSignedSleepBinary(
            identifier: "com.TranPhuong319.Helper",
            signIdentity: Self.selfSignedCertSHA1
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (proc, token) = try spawnAndFetchAuditToken(binaryURL: binaryURL)
        defer {
            kill(proc.processIdentifier, SIGKILL)
            proc.waitUntilExit()
        }

        let passesMainApp = CodeSignatureValidator.validate(
            auditToken: token,
            requirement: CodeSignatureValidator.mainAppRequirement
        )
        let passesProjectRoot = CodeSignatureValidator.validate(
            auditToken: token,
            requirement: CodeSignatureValidator.projectRootRequirement
        )

        #expect(passesMainApp == false)
        #expect(passesProjectRoot == true)
    }

    @Test("Ad-hoc signed binary (--sign -) fails both mainAppRequirement and projectRootRequirement")
    func adHocSignedBinaryFailsBothRequirements() throws {
        let (binaryURL, tempDir) = try makeSignedSleepBinary(
            identifier: "com.TranPhuong319.AppLocker",
            signIdentity: "-"
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let (proc, token) = try spawnAndFetchAuditToken(binaryURL: binaryURL)
        defer {
            kill(proc.processIdentifier, SIGKILL)
            proc.waitUntilExit()
        }

        let passesMainApp = CodeSignatureValidator.validate(
            auditToken: token,
            requirement: CodeSignatureValidator.mainAppRequirement
        )
        let passesProjectRoot = CodeSignatureValidator.validate(
            auditToken: token,
            requirement: CodeSignatureValidator.projectRootRequirement
        )

        #expect(passesMainApp == false)
        #expect(passesProjectRoot == false)
    }

    @Test("cdHash(for:) extracts 40-char hex CDHash matching /usr/bin/codesign -dvvv output")
    func cdHashExtractionMatchesCodesignOutput() throws {
        let (binaryURL, tempDir) = try makeSignedSleepBinary(
            identifier: "com.TranPhuong319.AppLocker",
            signIdentity: Self.selfSignedCertSHA1
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let extractedHash = try #require(cdHash(for: binaryURL.path))
        #expect(extractedHash.count == 40)

        let pipe = Pipe()
        let codesignInfo = Process()
        codesignInfo.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        codesignInfo.arguments = ["-dvvv", binaryURL.path]
        codesignInfo.standardError = pipe
        try codesignInfo.run()
        codesignInfo.waitUntilExit()

        let outputData = pipe.fileHandleForReading.readDataToEndOfFile()
        let outputString = String(data: outputData, encoding: .utf8) ?? ""
        #expect(outputString.lowercased().contains("cdhash=\(extractedHash.lowercased())"))
    }
}

// MARK: - Adversarial Spoofing, Config/UserDefaults Tampering & XPC PID Recycling Matrix

@Suite("Adversarial Security & Tamper Matrix Tests", .serialized)
struct AdversarialSecurityMatrixTests {
    @Test("Spoofed updater or installer without root certificate is denied overwriting AppLocker.app or ESExtension")
    func spoofedUpdaterDeniedOverwritingAppAndSystemExtension() throws {
        let (spoofProc, tempDir) = try EndpointSecurityTestSupport.spawnTemporarySleepProcess()
        let spoofPID = spoofProc.processIdentifier
        defer {
            kill(spoofPID, SIGKILL)
            kill(spoofPID, SIGCONT)
            spoofProc.waitUntilExit()
            try? FileManager.default.removeItem(at: tempDir)
        }

        let manager = ESManager(isTesting: true)
        let realSpoofToken = try #require(ESManager.auditToken(for: spoofPID))
        let sysExtBinary = "/Applications/AppLocker.app/Contents/Library/SystemExtensions/"
            + "com.TranPhuong319.AppLocker.ESExtension.systemextension/Contents/MacOS/ESExtension"

        let attackVectors: [FileAuthEventContext] = [
            FileAuthEventContext(
                eventType: ES_EVENT_TYPE_AUTH_RENAME, processPID: spoofPID,
                processAuditToken: realSpoofToken, signingID: "org.sparkle-project.Sparkle.Autoupdate",
                primaryPath: "/tmp/SpoofedUpdate/AppLocker.app", isRenameToNewPath: true,
                renameNewDir: "/Applications", renameNewFilename: "AppLocker.app"
            ),
            FileAuthEventContext(
                eventType: ES_EVENT_TYPE_AUTH_RENAME, processPID: spoofPID,
                processAuditToken: realSpoofToken, signingID: "com.TranPhuong319.AppLocker",
                primaryPath: "/tmp/SpoofedUpdate/AppLocker.app",
                secondaryPath: "/Applications/AppLocker.app", isRenameToNewPath: false
            ),
            FileAuthEventContext(
                eventType: ES_EVENT_TYPE_AUTH_UNLINK, processPID: spoofPID,
                processAuditToken: realSpoofToken, signingID: "com.TranPhuong319.AppLocker",
                primaryPath: sysExtBinary
            ),
            FileAuthEventContext(
                eventType: ES_EVENT_TYPE_AUTH_OPEN, processPID: spoofPID,
                processAuditToken: realSpoofToken, signingID: "com.TranPhuong319.AppLocker",
                primaryPath: sysExtBinary, openFlags: 0x00000002 | Int32(O_TRUNC)
            )
        ]

        for vector in attackVectors {
            let (valve, responder) = EndpointSecurityTestSupport.makeTestValve(eventType: vector.eventType)
            manager.evaluateFileAuth(context: vector, valve: valve)
            #expect(responder.callCount == 1)
            #expect(responder.lastResult == ES_AUTH_RESULT_DENY)
            #expect(responder.lastCache == false)
        }
    }

    @Test("Spoofed AppLocker binary with fake signingID fails self-execution exemption and gets blocked")
    func spoofedAppLockerSelfExecutionDeniedAndBlocked() throws {
        let (childProc, tempDir) = try EndpointSecurityTestSupport.spawnTemporarySleepProcess()
        let childPID = childProc.processIdentifier
        defer {
            kill(childPID, SIGKILL)
            kill(childPID, SIGCONT)
            childProc.waitUntilExit()
            try? FileManager.default.removeItem(at: tempDir)
        }

        let realToken = try #require(ESManager.auditToken(for: childPID))
        let uid = audit_token_to_euid(realToken)
        let manager = ESManager(isTesting: true)

        #expect(manager.isAppLockerSelfExecution(
            signingID: "com.TranPhuong319.AppLocker", token: realToken, pid: childPID
        ) == false)

        let fakeHashData = Data(repeating: 0xBB, count: 20)
        let fakeHashHex = fakeHashData.hexEncodedString
        manager.stateLock.withLock { manager.lockedCDHashes[uid] = [fakeHashHex] }

        let execCtx = ExecEventContext(
            targetPID: childPID, targetAuditToken: realToken, uid: uid,
            path: tempDir.appendingPathComponent("sleep_test_bin").path,
            signingID: "com.TranPhuong319.AppLocker", cdhashData: fakeHashData, cdhashHex: fakeHashHex
        )
        #expect(manager.evaluateNotifyExec(context: execCtx) == true)
        #expect(manager.isPendingVerification(pid: childPID) == true)
    }

    @Test("Config.plist corruption, isDisabled sync, UserDefaults isolation, and Multi-UID / Telephony spoof checks")
    @MainActor
    func configTamperingUserDefaultsIsolationAndMultiUidMatrix() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppLockerAdvConfig-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let suiteName = "com.TranPhuong319.AdvTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let uidA = getuid()
        let uidB: uid_t = (uidA == 502) ? 501 : 502
        // 1. Corrupted binary plist fails closed without crashing
        let corruptURL = UserConfig.configURL(for: 999, baseDirectoryURL: tempDir)
        try FileManager.default.createDirectory(
            at: corruptURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("CORRUPT_BINARY_PLIST_0xDEAD".utf8).write(to: corruptURL)
        #expect(UserConfig.load(for: 999, baseDirectoryURL: tempDir) == nil)

        // 2. Save valid config for uidA (active) and uidB (disabled)
        let lockedApp = LockedAppConfig(
            bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app",
            name: "Notes", cdhash: "1122334455667788990011223344556677889900"
        )
        let storeA = ConfigStore(baseDirectoryURL: tempDir, userDefaults: defaults, uid: uidA)
        storeA.save(
            apps: [lockedApp.path: lockedApp],
            isDisabled: false,
            allowIncomingCalls: true,
            autoLockTimeoutMinutes: 10
        )
        let storeB = ConfigStore(baseDirectoryURL: tempDir, userDefaults: defaults, uid: uidB)
        storeB.save(apps: [lockedApp.path: lockedApp], isDisabled: true, allowIncomingCalls: false)

        // 3. Tamper with UserDefaults keys -> ESManager & ConfigStore remain unaffected
        defaults.set(false, forKey: "isExtensionInstalled")
        defaults.set(true, forKey: "isDisabled")
        defaults.set(999_999, forKey: "autoLockTimeoutMinutes")
        defaults.set(-500, forKey: "batchAuthCountdownSeconds")
        #expect(storeA.load().isDisabled == false && storeA.load().autoLockTimeoutMinutes == 10)

        try verifyMultiUidAndTelephonySpoof(tempDir: tempDir, uidA: uidA, uidB: uidB, defaults: defaults)
    }

    @MainActor
    private func verifyMultiUidAndTelephonySpoof(
        tempDir: URL, uidA: uid_t, uidB: uid_t, defaults: UserDefaults
    ) throws {
        let manager = ESManager(isTesting: true, baseConfigDirectoryURL: tempDir)
        manager.loadInitialConfigSync()
        let hashHex = "1122334455667788990011223344556677889900"
        let notesExec = "/System/Applications/Notes.app/Contents/MacOS/Notes"
        #expect(manager.isProcessBlocked(
            path: notesExec, cdhashData: Data(repeating: 0x11, count: 20),
            cdhashHex: hashHex, signingID: "com.apple.Notes", uid: uidA
        ) == true)
        #expect(manager.isProcessBlocked(
            path: notesExec, cdhashData: Data(repeating: 0x11, count: 20),
            cdhashHex: hashHex, signingID: "com.apple.Notes", uid: uidB
        ) == false)

        let faceTimeExec = "/System/Applications/FaceTime.app/Contents/MacOS/FaceTime"
        try #require(FileManager.default.fileExists(atPath: faceTimeExec))
        manager.stateLock.withLock { manager.isIncomingCallActive = true }
        #expect(manager.isAllowedIncomingCall(
            signingID: "com.apple.FaceTime", path: faceTimeExec, uid: uidA
        ) == true)
        #expect(manager.isAllowedIncomingCall(
            signingID: "com.apple.FaceTime", path: "/tmp/FakeFaceTime.app/Contents/MacOS/FaceTime", uid: uidA
        ) == false)

        let coordinator = AuthCoordinator()
        coordinator.dependencies.userDefaults = defaults
        coordinator.dependencies.refreshWatchdog = { _ in }
        coordinator.dependencies.sleep = { _ in try await Task.sleep(for: .seconds(3600)) }
        coordinator.startOrResetCountdownTimer()
        #expect(coordinator.remainingSeconds == 30)
        coordinator.stopCountdownTimer()

        // 4. Verify ESTamper enforces per-UID isolation even for an authenticated Main App PID (with 0o777 folders)
        try verifyCrossUidFileIsolation(manager: manager, uidA: uidA, uidB: uidB)
    }

    private func verifyCrossUidFileIsolation(
        manager: ESManager,
        uidA: uid_t,
        uidB: uid_t
    ) throws {
        let (authProc, sleepTempDir) = try EndpointSecurityTestSupport.spawnTemporarySleepProcess()
        let authPID = authProc.processIdentifier
        defer {
            kill(authPID, SIGKILL)
            kill(authPID, SIGCONT)
            authProc.waitUntilExit()
            try? FileManager.default.removeItem(at: sleepTempDir)
        }
        let tokenUIDA = try #require(ESManager.auditToken(for: authPID))
        let resolvedUID = audit_token_to_euid(tokenUIDA)
        manager.processIDLock.withLock {
            manager.authenticatedMainAppsByUID[resolvedUID] = (
                pid: authPID,
                version: audit_token_to_pidversion(tokenUIDA)
            )
        }

        let ownWriteCtx = FileAuthEventContext(
            eventType: ES_EVENT_TYPE_AUTH_OPEN, processPID: authPID, processAuditToken: tokenUIDA,
            primaryPath: "/Users/Shared/AppLocker/\(uidA)/config.plist", openFlags: 0x00000002
        )
        let (ownWriteValve, ownWriteResp) = EndpointSecurityTestSupport.makeTestValve(
            eventType: ES_EVENT_TYPE_AUTH_OPEN
        )
        manager.evaluateFileAuth(context: ownWriteCtx, valve: ownWriteValve)
        #expect(ownWriteResp.lastResult == ES_AUTH_RESULT_ALLOW)

        let crossUidUnlinkCtx = FileAuthEventContext(
            eventType: ES_EVENT_TYPE_AUTH_UNLINK, processPID: authPID, processAuditToken: tokenUIDA,
            primaryPath: "/Users/Shared/AppLocker/\(uidB)/config.plist"
        )
        let (crossUidValve, crossUidUnlinkResp) = EndpointSecurityTestSupport.makeTestValve(
            eventType: ES_EVENT_TYPE_AUTH_UNLINK
        )
        manager.evaluateFileAuth(context: crossUidUnlinkCtx, valve: crossUidValve)
        #expect(crossUidUnlinkResp.lastResult == ES_AUTH_RESULT_DENY)
    }
}
