//
//  LockedAppConfig.swift
//  AppLocker
//
//  Created by Doe Phương on 27/9/25.
//

import Darwin
import Foundation
import OSLog

struct LockedAppConfig: Codable, Hashable, Sendable {
    let bundleID: String
    let path: String
    var execFile: String?
    var name: String?
    var cdhash: String?

    var isHidden: Bool?

    init(
        bundleID: String,
        path: String,
        execFile: String? = nil,
        name: String? = nil,
        cdhash: String? = nil,
        isHidden: Bool? = false
    ) {
        self.bundleID = bundleID
        self.path = path
        self.execFile = execFile
        self.name = name
        self.cdhash = cdhash
        self.isHidden = isHidden
    }

    #if DEBUG
    /// Convenience initializer for mock data in Previews
    static func mock(for app: InstalledApp) -> LockedAppConfig {
        LockedAppConfig(
            bundleID: app.bundleID,
            path: app.path,
            execFile: app.name,
            name: app.name,
            cdhash: "mock_cdhash_hash",
            isHidden: false
        )
    }
    #endif
}

struct UserConfig: Codable, Sendable {
    var isDisabled: Bool
    var apps: [LockedAppConfig]
    var allowIncomingCalls: Bool?
    var autoLockTimeoutMinutes: Int?

    init(
        isDisabled: Bool,
        apps: [LockedAppConfig],
        allowIncomingCalls: Bool? = nil,
        autoLockTimeoutMinutes: Int? = nil
    ) {
        self.isDisabled = isDisabled
        self.apps = apps
        self.allowIncomingCalls = allowIncomingCalls
        self.autoLockTimeoutMinutes = autoLockTimeoutMinutes
    }
}

extension UserConfig {
    static let baseDirectoryURL = URL(fileURLWithPath: "/Users/Shared/AppLocker")

    static func configURL(for uid: uid_t, baseDirectoryURL: URL = UserConfig.baseDirectoryURL) -> URL {
        baseDirectoryURL
            .appendingPathComponent(String(uid), isDirectory: true)
            .appendingPathComponent("config.plist")
    }

    static func readRegularNonSymlinkData(at fileURL: URL) -> Data? {
        var dirStat = stat()
        let parentPath = fileURL.deletingLastPathComponent().path
        guard lstat(parentPath, &dirStat) == 0,
              (dirStat.st_mode & S_IFMT) == S_IFDIR else {
            return nil
        }

        let fileDescriptor = open(fileURL.path, O_RDONLY | O_NOFOLLOW)
        guard fileDescriptor >= 0 else { return nil }
        defer { close(fileDescriptor) }

        var fileStat = stat()
        guard fstat(fileDescriptor, &fileStat) == 0,
              (fileStat.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }

        let handle = FileHandle(fileDescriptor: fileDescriptor, closeOnDealloc: false)
        return try? handle.readToEnd()
    }

    static func load(for uid: uid_t, baseDirectoryURL: URL = UserConfig.baseDirectoryURL) -> UserConfig? {
        var baseStat = stat()
        guard lstat(baseDirectoryURL.path, &baseStat) == 0,
              (baseStat.st_mode & S_IFMT) == S_IFDIR else {
            return nil
        }

        let fileURL = configURL(for: uid, baseDirectoryURL: baseDirectoryURL)
        guard let data = readRegularNonSymlinkData(at: fileURL) else {
            return nil
        }
        let decoder = PropertyListDecoder()
        if let config = try? decoder.decode(UserConfig.self, from: data) {
            return config
        }
        if let apps = try? decoder.decode([LockedAppConfig].self, from: data) {
            return UserConfig(isDisabled: false, apps: apps)
        }
        return nil
    }

    static func loadAll(baseDirectoryURL: URL = UserConfig.baseDirectoryURL) -> [uid_t: UserConfig] {
        var baseStat = stat()
        guard lstat(baseDirectoryURL.path, &baseStat) == 0,
              (baseStat.st_mode & S_IFMT) == S_IFDIR else {
            return [:]
        }

        let items: [String]
        do {
            items = try FileManager.default.contentsOfDirectory(atPath: baseDirectoryURL.path)
        } catch {
            Logfile.policy.error(
                "[Config] Failed to list base directory: \(error.localizedDescription, privacy: .public)"
            )
            return [:]
        }
        var result: [uid_t: UserConfig] = [:]
        for item in items {
            guard let uid = uid_t(item),
                  String(uid) == item,
                  let config = load(for: uid, baseDirectoryURL: baseDirectoryURL) else { continue }
            result[uid] = config
        }
        return result
    }
}
