//
//  LockES+LockOperations.swift
//  AppLocker
//
//  Created by Doe Phương on 1/11/26.
//

import AppKit
import Foundation

// MARK: - App Lock Operations & List Management
extension LockES {
    /// Toggle lock state for a set of application paths asynchronously without blocking `@MainActor`.
    func toggleLockAsync(for paths: [String]) async {
        let previousLockedApps = lockedApps
        var hasConfigChanged = false
        var pathsToResolve: [(path: String, knownName: String?)] = []

        for path in paths {
            if lockedApps.removeValue(forKey: path) != nil {
                hasConfigChanged = true
            } else {
                let knownName = allApps.first(where: { $0.path == path })?.name
                pathsToResolve.append((path: path, knownName: knownName))
            }
        }

        if !pathsToResolve.isEmpty {
            let resolved = await Task.detached(priority: .userInitiated) {
                pathsToResolve.compactMap { entry in
                    Self.resolveLockedAppConfig(for: entry.path, knownName: entry.knownName)
                }
            }.value
            for config in resolved {
                lockedApps[config.path] = config
                hasConfigChanged = true
            }
        }

        if hasConfigChanged && !save() {
            lockedApps = previousLockedApps
        }
    }

    /// Synchronous toggle lock state (used by synchronous unit tests).
    func toggleLock(for paths: [String]) {
        let previousLockedApps = lockedApps
        var hasConfigChanged = false

        for path in paths {
            if lockedApps.removeValue(forKey: path) != nil {
                hasConfigChanged = true
            } else {
                let knownName = allApps.first(where: { $0.path == path })?.name
                if let config = Self.resolveLockedAppConfig(for: path, knownName: knownName) {
                    lockedApps[path] = config
                    hasConfigChanged = true
                }
            }
        }

        if hasConfigChanged && !save() {
            lockedApps = previousLockedApps
        }
    }

    private nonisolated static func resolveLockedAppConfig(
        for path: String,
        knownName: String?
    ) -> LockedAppConfig? {
        guard let bundle = Bundle(url: URL(fileURLWithPath: path)) else {
            Logfile.policy.error("[LockES] Cannot create Bundle for \(path, privacy: .public)")
            return nil
        }

        var resolvedExecPath = bundle.executablePath
        if resolvedExecPath == nil {
            let appName = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            let potentialPath = "\(path)/Contents/MacOS/\(appName)"
            resolvedExecPath = FileManager.default.fileExists(atPath: potentialPath) ? potentialPath : nil
        }

        guard let execPath = resolvedExecPath else {
            Logfile.policy.error("[LockES] Cannot resolve executable path for \(path, privacy: .public)")
            return nil
        }

        let execName = URL(fileURLWithPath: execPath).lastPathComponent
        let fallbackOriginal = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let appName = knownName ?? InstalledApp.resolveDisplayName(at: path, fallback: fallbackOriginal)
        let cdhash = cdHash(for: execPath) ?? cdHash(for: path)
        let bundleID = bundle.bundleIdentifier ?? ""

        return LockedAppConfig(
            bundleID: bundleID,
            path: path,
            execFile: execName,
            name: appName,
            cdhash: cdhash
        )
    }

    /// Mark locked apps as hidden in the locked list.
    func hideApps(for paths: [String]) {
        let previousLockedApps = lockedApps
        var hasConfigChanged = false
        for path in paths where lockedApps[path] != nil {
            lockedApps[path]?.isHidden = true
            hasConfigChanged = true
        }
        if hasConfigChanged && !save() {
            lockedApps = previousLockedApps
        }
    }

    /// Unhide previously hidden locked apps.
    func unhideApps(for paths: [String]) {
        let previousLockedApps = lockedApps
        var hasConfigChanged = false
        for path in paths where lockedApps[path]?.isHidden == true {
            lockedApps[path]?.isHidden = false
            hasConfigChanged = true
        }
        if hasConfigChanged && !save() {
            lockedApps = previousLockedApps
        }
    }

    /// Remove applications completely from the locked configuration.
    func removeApps(for paths: [String]) {
        let previousLockedApps = lockedApps
        var hasConfigChanged = false
        for path in paths where lockedApps.removeValue(forKey: path) != nil {
            hasConfigChanged = true
        }
        if hasConfigChanged && !save() {
            lockedApps = previousLockedApps
        }
    }

    /// Migrate an app configuration from an old path to a new path.
    func migrateApp(from oldPath: String, to newPath: String) {
        let previousLockedApps = lockedApps
        guard applyMigrationEntry(from: oldPath, to: newPath) else { return }
        guard save() else {
            lockedApps = previousLockedApps
            return
        }
        verifyAndHealLockedCDHashes()
    }

    /// Check and migrate any apps whose bundle identifier matches but path has changed.
    @discardableResult
    func migrateRenamedApps(allApps: [InstalledApp]) -> Bool {
        let previousLockedApps = lockedApps
        var migratedAny = false
        for (path, config) in previousLockedApps {
            guard !FileManager.default.fileExists(atPath: path),
                  let newApp = allApps.first(where: {
                      !config.bundleID.isEmpty && $0.bundleID == config.bundleID && $0.path != path
                  }) else { continue }
            if applyMigrationEntry(from: path, to: newApp.path) {
                migratedAny = true
            }
        }
        guard migratedAny else { return false }
        guard save() else {
            lockedApps = previousLockedApps
            return false
        }
        verifyAndHealLockedCDHashes()
        return true
    }

    private func applyMigrationEntry(from oldPath: String, to newPath: String) -> Bool {
        guard let config = lockedApps.removeValue(forKey: oldPath) else { return false }
        let fallbackName = URL(fileURLWithPath: newPath).deletingPathExtension().lastPathComponent
        let execName = Bundle(url: URL(fileURLWithPath: newPath))?.executableURL?.lastPathComponent
            ?? fallbackName
        let appName = InstalledApp.resolveDisplayName(at: newPath, fallback: config.name ?? fallbackName)
        lockedApps[newPath] = LockedAppConfig(
            bundleID: config.bundleID,
            path: newPath,
            execFile: execName,
            name: appName,
            cdhash: config.cdhash,
            isHidden: config.isHidden
        )
        return true
    }
}
