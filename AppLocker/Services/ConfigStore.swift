//
//  ConfigStore.swift
//  AppLocker
//
//  Created by Doe Phương on 27/9/25.
//

import Darwin
import Foundation
import OSLog

struct ConfigLoadResult {
    let apps: [String: LockedAppConfig]
    let isDisabled: Bool
    let allowIncomingCalls: Bool
    let autoLockTimeoutMinutes: Int
}

final class ConfigStore: @unchecked Sendable {
    static let shared = ConfigStore()

    let baseDirectoryURL: URL
    let userDefaults: UserDefaults
    let currentUID: uid_t
    let customSelfBundleID: String?
    let customSelfBundlePath: String?
    private let ioLock = NSRecursiveLock()

    var userDirectoryURL: URL {
        configURL.deletingLastPathComponent()
    }

    var configURL: URL {
        UserConfig.configURL(for: currentUID, baseDirectoryURL: baseDirectoryURL)
    }

    init(
        baseDirectoryURL: URL = UserConfig.baseDirectoryURL,
        userDefaults: UserDefaults = .standard,
        uid: uid_t = getuid(),
        selfBundleID: String? = nil,
        selfBundlePath: String? = nil
    ) {
        self.baseDirectoryURL = baseDirectoryURL
        self.userDefaults = userDefaults
        self.currentUID = uid
        self.customSelfBundleID = selfBundleID
        self.customSelfBundlePath = selfBundlePath
        ensureDirectoryExists(self.baseDirectoryURL, permissions: 0o1777)
        ensureDirectoryExists(userDirectoryURL, permissions: 0o755)
    }

    func ensureDirectoryExists(_ url: URL, permissions: mode_t = 0o755) {
        #if DEBUG
        guard !PreviewEnvironment.isRunningInPreview else { return }
        #endif
        var existingStat = stat()
        if lstat(url.path, &existingStat) == 0 {
            guard (existingStat.st_mode & S_IFMT) == S_IFDIR else {
                Logfile.policy.error("[ConfigStore] Refusing non-directory/symlink at \(url.path, privacy: .public)")
                return
            }
            _ = chmod(url.path, permissions)
            return
        }
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: Int(permissions)]
        do {
            try FileManager.default.createDirectory(
                at: url,
                withIntermediateDirectories: true,
                attributes: attributes
            )
            // Explicitly call chmod to bypass process umask and heal existing directory permissions
            _ = chmod(url.path, permissions)
        } catch {
            Logfile.policy.error(
                """
                [ConfigStore] Failed to create directory at \(url.path, privacy: .public): \
                \(error.localizedDescription, privacy: .public)
                """
            )
        }
    }

    func performHandshake(completion: @escaping @Sendable (Bool) -> Void) {
        guard ExtensionInstaller.isExtensionInstalled else {
            completion(false)
            return
        }
        let currentProcessID = getpid()
        ESXPCClient.shared.allowConfigAccess(currentProcessID) { success in
            completion(success)
        }
    }

    func load() -> ConfigLoadResult {
        ioLock.lock()
        defer { ioLock.unlock() }
        migrateLegacyConfigIfNeeded()

        let verifyOwnership = (currentUID == getuid())
        guard let config = UserConfig.load(
            for: currentUID,
            baseDirectoryURL: baseDirectoryURL,
            verifyOwnership: verifyOwnership
        ) else {
            return ConfigLoadResult(
                apps: [:],
                isDisabled: false,
                allowIncomingCalls: false,
                autoLockTimeoutMinutes: userDefaults.integer(forKey: "autoLockTimeoutMinutes")
            )
        }

        var apps: [String: LockedAppConfig] = [:]
        for app in config.apps {
            apps[app.path] = app
        }

        let autoLockTimeout = config.autoLockTimeoutMinutes
            ?? userDefaults.integer(forKey: "autoLockTimeoutMinutes")

        var needsSave = config.autoLockTimeoutMinutes == nil
        sanitizeAppsSelfLockout(&apps, needsSave: &needsSave)

        if needsSave {
            save(
                apps: apps,
                isDisabled: config.isDisabled,
                allowIncomingCalls: config.allowIncomingCalls ?? false,
                autoLockTimeoutMinutes: autoLockTimeout
            )
        }

        return ConfigLoadResult(
            apps: apps,
            isDisabled: config.isDisabled,
            allowIncomingCalls: config.allowIncomingCalls ?? false,
            autoLockTimeoutMinutes: autoLockTimeout
        )
    }

    @discardableResult
    func save(
        apps map: [String: LockedAppConfig],
        isDisabled: Bool,
        allowIncomingCalls: Bool = false,
        autoLockTimeoutMinutes: Int = 0
    ) -> Bool {
        #if DEBUG
        guard !PreviewEnvironment.isRunningInPreview else { return true }
        #endif
        ioLock.lock()
        defer { ioLock.unlock() }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary

        do {
            ensureDirectoryExists(baseDirectoryURL, permissions: 0o1777)
            ensureDirectoryExists(userDirectoryURL, permissions: 0o755)
            var dirStat = stat()
            guard lstat(userDirectoryURL.path, &dirStat) == 0,
                  (dirStat.st_mode & S_IFMT) == S_IFDIR else {
                return false
            }
            if currentUID == getuid(), dirStat.st_uid != currentUID {
                Logfile.policy.error(
                    """
                    [ConfigStore] Refusing save into directory not owned by UID \(self.currentUID, privacy: .public): \
                    owner=\(dirStat.st_uid, privacy: .public)
                    """
                )
                return false
            }

            let userConfig = UserConfig(
                isDisabled: isDisabled,
                apps: Array(map.values),
                allowIncomingCalls: allowIncomingCalls,
                autoLockTimeoutMinutes: autoLockTimeoutMinutes
            )
            let plistData = try encoder.encode(userConfig)
            try plistData.write(to: configURL, options: .atomic)

            var attributes = [FileAttributeKey: Any]()
            attributes[.posixPermissions] = 0o644
            try FileManager.default.setAttributes(attributes, ofItemAtPath: configURL.path)

            Logfile.policy.debug(
                """
                [ConfigStore] Saved \(map.count, privacy: .public) apps for uid \
                \(self.currentUID, privacy: .public) at \(self.configURL.path, privacy: .public)
                """
            )
            return true
        } catch {
            Logfile.policy.error("[ConfigStore] Save failed: \(error.localizedDescription)")
            return false
        }
    }

    @discardableResult
    func removeConfig(purgeAll: Bool = false) -> Bool {
        #if DEBUG
        guard !PreviewEnvironment.isRunningInPreview else { return true }
        #endif
        if userDefaults === UserDefaults.standard, let domain = Bundle.main.bundleIdentifier {
            userDefaults.removePersistentDomain(forName: domain)
        }
        do {
            let targetURL = purgeAll ? baseDirectoryURL : userDirectoryURL
            if FileManager.default.fileExists(atPath: targetURL.path) {
                try FileManager.default.removeItem(at: targetURL)
            }
            return true
        } catch {
            Logfile.policy.error("[ConfigStore] Error deleting config directory: \(error.localizedDescription)")
            return false
        }
    }
}
