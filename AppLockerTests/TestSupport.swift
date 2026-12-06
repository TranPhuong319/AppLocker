//
//  TestSupport.swift
//  AppLockerTests
//
//  Created by Doe Phương on 4/12/26.
//

import Foundation
import Testing

@MainActor
struct IsolatedStateEnv {
    let tempDir: URL
    let defaultsSuiteName: String
    let userDefaults: UserDefaults
    let configStore: ConfigStore
    let manager: LockES

    func makeAppBundle(
        name: String,
        bundleID: String,
        executableName: String? = nil,
        copyBinaryFrom sourceBinaryPath: String? = nil
    ) throws -> URL {
        let execName = executableName ?? name
        let appURL = tempDir.appendingPathComponent("\(name).app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let macOSURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOSURL, withIntermediateDirectories: true)

        let infoPlist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": execName,
            "CFBundleName": name
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
        try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))

        let execURL = macOSURL.appendingPathComponent(execName)
        if let sourceBinaryPath {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: sourceBinaryPath), to: execURL)
        } else {
            try Data("#!/bin/sh\n".utf8).write(to: execURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)
        }
        return appURL
    }

    func cleanup() {
        userDefaults.removePersistentDomain(forName: defaultsSuiteName)
        try? FileManager.default.removeItem(at: tempDir)
    }

    static func make(prefix: String = "AppLockerStateTests", uid: uid_t = getuid()) throws -> IsolatedStateEnv {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let suiteName = "com.TranPhuong319.\(prefix).\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let store = ConfigStore(baseDirectoryURL: tempDir, userDefaults: defaults, uid: uid)
        return IsolatedStateEnv(
            tempDir: tempDir,
            defaultsSuiteName: suiteName,
            userDefaults: defaults,
            configStore: store,
            manager: LockES(configStore: store)
        )
    }
}

enum TestSupport {
    @MainActor
    static func makeAuthCoordinator(shortSleepYields: Bool = true) -> AuthCoordinator {
        let coordinator = AuthCoordinator()
        coordinator.dependencies.isBatchWindowVisible = { false }
        coordinator.dependencies.showBatchWindow = {}
        coordinator.dependencies.hideBatchWindow = {}
        coordinator.dependencies.sendBlockedNotification = { _ in }
        coordinator.dependencies.cancelAuth = {}
        coordinator.dependencies.refreshWatchdog = { _ in }
        coordinator.dependencies.processPendingApps = { _, _, _ in }
        coordinator.dependencies.sleep = { duration in
            if !shortSleepYields || duration < .seconds(1) {
                await Task.yield()
            } else {
                try await Task.sleep(for: duration)
            }
        }
        return coordinator
    }

    static func waitUntil(
        timeout: Duration = .seconds(2),
        pollInterval: Duration = .milliseconds(10),
        condition: @Sendable () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !(await condition()) && ContinuousClock.now < deadline {
            try await Task.sleep(for: pollInterval)
        }
    }

    @MainActor
    static func waitUntilMain(
        timeout: Duration = .seconds(2),
        pollInterval: Duration = .milliseconds(10),
        condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: pollInterval)
        }
    }
}
