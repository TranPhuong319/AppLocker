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

    static func readRegularNonSymlinkData(
        at fileURL: URL,
        expectedDirectoryOwnerUID: uid_t? = nil,
        allowedFileOwnerUIDs: Set<uid_t>? = nil
    ) -> Data? {
        let parentPath = fileURL.deletingLastPathComponent().path
        let dirDescriptor = open(parentPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirDescriptor >= 0 else { return nil }
        defer { close(dirDescriptor) }

        var dirStat = stat()
        guard fstat(dirDescriptor, &dirStat) == 0,
              (dirStat.st_mode & S_IFMT) == S_IFDIR else {
            return nil
        }
        if let expectedDirectoryOwnerUID, dirStat.st_uid != expectedDirectoryOwnerUID {
            Logfile.policy.error(
                """
                [Config] Rejecting directory not owned by UID \(expectedDirectoryOwnerUID, privacy: .public): \
                owner=\(dirStat.st_uid, privacy: .public)
                """
            )
            return nil
        }

        let fileDescriptor = openat(dirDescriptor, fileURL.lastPathComponent, O_RDONLY | O_NOFOLLOW)
        guard fileDescriptor >= 0 else { return nil }
        defer { close(fileDescriptor) }

        var fileStat = stat()
        guard fstat(fileDescriptor, &fileStat) == 0,
              (fileStat.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        if let allowedFileOwnerUIDs, !allowedFileOwnerUIDs.contains(fileStat.st_uid) {
            Logfile.policy.error(
                """
                [Config] Rejecting config file owned by unexpected UID \(fileStat.st_uid, privacy: .public) \
                at \(fileURL.path, privacy: .public)
                """
            )
            return nil
        }

        let handle = FileHandle(fileDescriptor: fileDescriptor, closeOnDealloc: false)
        return try? handle.readToEnd()
    }

    static func load(
        for uid: uid_t,
        baseDirectoryURL: URL = UserConfig.baseDirectoryURL,
        verifyOwnership: Bool = true
    ) -> UserConfig? {
        var baseStat = stat()
        guard lstat(baseDirectoryURL.path, &baseStat) == 0,
              (baseStat.st_mode & S_IFMT) == S_IFDIR else {
            return nil
        }

        let fileURL = configURL(for: uid, baseDirectoryURL: baseDirectoryURL)
        guard let data = readRegularNonSymlinkData(
            at: fileURL,
            expectedDirectoryOwnerUID: verifyOwnership ? uid : nil,
            allowedFileOwnerUIDs: verifyOwnership ? [uid] : nil
        ) else {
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

    static func loadAll(
        baseDirectoryURL: URL = UserConfig.baseDirectoryURL,
        verifyOwnership: Bool = true
    ) -> [uid_t: UserConfig] {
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
                  let config = load(
                      for: uid,
                      baseDirectoryURL: baseDirectoryURL,
                      verifyOwnership: verifyOwnership
                  ) else { continue }
            result[uid] = config
        }
        return result
    }
}
