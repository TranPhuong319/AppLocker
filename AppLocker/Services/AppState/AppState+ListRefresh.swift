//
//  AppState+ListRefresh.swift
//  AppLocker
//
//  Created by Doe Phương on 9/10/26.
//

import AppKit
import Foundation

extension AppState {
    func refreshAppLists() {
        let scannedApps = installedAppsProvider()
        let allApps = scannedApps.isEmpty ? manager.allApps : scannedApps

        if manager.migrateRenamedApps(allApps: allApps) {
            // In production, migrateApp() -> save() posts .lockedAppsDidChange which triggers refreshAppLists().
            // Mock instances do not register NotificationCenter observers, so refresh directly here.
            if isMock {
                refreshAppLists()
            }
            return
        }

        let appsByPath = Dictionary(allApps.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let appsByBundleID = Dictionary(
            allApps.compactMap { $0.bundleID.isEmpty ? nil : ($0.bundleID, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let summary = collectLockedAppsSummary(appsByPath: appsByPath, appsByBundleID: appsByBundleID)

        if !summary.appsToUnhide.isEmpty {
            manager.unhideApps(for: summary.appsToUnhide)
            if isMock {
                refreshAppLists()
                return
            }
        }
        if summary.hasPendingCheck { schedulePendingMissingCheck() }

        let lockedPathSet = Set(manager.lockedApps.keys)
        let unlockable = allApps
            .filter { !lockedPathSet.contains($0.path) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        self.confirmedMissingApps = summary.missingApps
        self.lockedAppObjects = summary.lockedApps
        self.unlockableApps = unlockable
        self.filteredLockedApps = summary.lockedApps.filter(matching: self.searchTextLockApps)
        self.filteredUnlockableApps = unlockable.filter(matching: self.searchTextUnlockableApps)
    }

    private struct LockedAppsSummary {
        let lockedApps: [InstalledApp]
        let missingApps: [InstalledApp]
        let appsToUnhide: [String]
        let hasPendingCheck: Bool
    }

    private func collectLockedAppsSummary(
        appsByPath: [String: InstalledApp],
        appsByBundleID: [String: InstalledApp]
    ) -> LockedAppsSummary {
        var missingApps: [InstalledApp] = []
        var appsToUnhide: [String] = []
        let now = Date()
        var hasPendingCheck = false

        let lockedApps: [InstalledApp] = manager.lockedApps.keys.compactMap { path -> InstalledApp? in
            guard let config = manager.lockedApps[path] else { return nil }
            let app = resolveLockedApp(
                path: path,
                config: config,
                appsByPath: appsByPath,
                appsByBundleID: appsByBundleID
            )
            let fileExists = FileManager.default.fileExists(atPath: path)
            var isHidden = config.isHidden == true

            if isHidden && fileExists {
                appsToUnhide.append(path)
                isHidden = false
                AppIconProvider.shared.invalidateIcon(for: path)
            }

            let (isConfirmed, isPending) = checkMissingStatus(
                path: path,
                isHidden: isHidden,
                now: now,
                fileExists: fileExists
            )
            if isConfirmed { missingApps.append(app) }
            if isPending { hasPendingCheck = true }

            guard !isHidden else { return nil }
            return app
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        return LockedAppsSummary(
            lockedApps: lockedApps,
            missingApps: missingApps,
            appsToUnhide: appsToUnhide,
            hasPendingCheck: hasPendingCheck
        )
    }

    private func resolveLockedApp(
        path: String,
        config: LockedAppConfig,
        appsByPath: [String: InstalledApp],
        appsByBundleID: [String: InstalledApp]
    ) -> InstalledApp {
        let fallbackOriginal = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let existingApp = appsByPath[path] ?? (config.bundleID.isEmpty ? nil : appsByBundleID[config.bundleID])

        let cachedName = existingApp?.name ?? (config.name?.isEmpty == false ? config.name : nil)
        let finalName = cachedName ?? InstalledApp.resolveDisplayName(at: path, fallback: fallbackOriginal)
        let originalName = existingApp?.originalName ?? fallbackOriginal
        let source: AppSource = path.hasPrefix("/System") ? .system : .user

        let bundleID = !config.bundleID.isEmpty ? config.bundleID : (existingApp?.bundleID ?? "")

        return InstalledApp(
            name: finalName,
            bundleID: bundleID,
            path: path,
            source: source,
            originalName: originalName
        )
    }
}
