//
//  ESManager+Config.swift
//  ESExtension
//
//  Created by Doe Phương on 6/2/26.
//

import Foundation
import os

private struct LoadedConfigs {
    let cdhashes: [uid_t: Set<String>]
    let bundlePaths: [uid_t: Set<String>]
    let bundleIDs: [uid_t: Set<String>]
    let mainExecPaths: [uid_t: Set<String>]
    let incomingCalls: [uid_t: Bool]
}

extension ESManager {
    var activeBaseConfigDirectoryURL: URL {
        customBaseConfigDirectoryURL ?? UserConfig.baseDirectoryURL
    }

    /// Đọc cấu hình từ tất cả các file /Users/Shared/AppLocker/<UID>/config.plist và cập nhật vào bộ nhớ ngay lập tức
    func loadInitialConfigSync() {
        let configs = readConfigsFromDisk()

        // Atomic Swap
        self.stateLock.withLock {
            self.lockedCDHashes = configs.cdhashes
            self.lockedBundlePaths = configs.bundlePaths
            self.lockedBundleIDs = configs.bundleIDs
            self.lockedMainExecPaths = configs.mainExecPaths
            self.allowIncomingCallsByUID = configs.incomingCalls
        }

        let totalApps = configs.bundlePaths.values.reduce(0) { $0 + $1.count }
        Logfile.endpointSecurity.info(
            """
            [ESConfig] Loaded \(totalApps, privacy: .public) apps for \
            \(configs.cdhashes.count, privacy: .public) users from per-user configs.
            """
        )
    }

    private func readConfigsFromDisk() -> LoadedConfigs {
        let baseURL = activeBaseConfigDirectoryURL
        let baseDir = baseURL.path
        guard FileManager.default.fileExists(atPath: baseDir) else {
            Logfile.endpointSecurity.debug(
                "[ESConfig] Base config directory not found at \(baseDir, privacy: .public). Clearing rules."
            )
            return LoadedConfigs(
                cdhashes: [:],
                bundlePaths: [:],
                bundleIDs: [:],
                mainExecPaths: [:],
                incomingCalls: [:]
            )
        }

        var newCDHashes: [uid_t: Set<String>] = [:]
        var newBundlePaths: [uid_t: Set<String>] = [:]
        var newBundleIDs: [uid_t: Set<String>] = [:]
        var newMainExecPaths: [uid_t: Set<String>] = [:]
        var newAllowIncomingCalls: [uid_t: Bool] = [:]

        let configs = UserConfig.loadAll(baseDirectoryURL: baseURL)
        for (uid, userConfig) in configs {
            newAllowIncomingCalls[uid] = userConfig.allowIncomingCalls ?? false

            guard !userConfig.isDisabled else { continue }
            let extracted = extractHashesAndPaths(from: userConfig.apps)
            newCDHashes[uid] = extracted.cdhashes
            newBundlePaths[uid] = extracted.bundlePaths
            newBundleIDs[uid] = extracted.bundleIDs
            newMainExecPaths[uid] = extracted.mainExecPaths
        }

        return LoadedConfigs(
            cdhashes: newCDHashes,
            bundlePaths: newBundlePaths,
            bundleIDs: newBundleIDs,
            mainExecPaths: newMainExecPaths,
            incomingCalls: newAllowIncomingCalls
        )
    }

    private struct ExtractedAppRules {
        let cdhashes: Set<String>
        let bundlePaths: Set<String>
        let bundleIDs: Set<String>
        let mainExecPaths: Set<String>
    }

    private func extractHashesAndPaths(from apps: [LockedAppConfig]) -> ExtractedAppRules {
        var cdhashes = Set<String>()
        var bundlePaths = Set<String>()
        var bundleIDs = Set<String>()
        var mainExecPaths = Set<String>()

        for app in apps {
            let path1 = app.path
            let path2 = (path1 as NSString).standardizingPath
            let realPath = URL(fileURLWithPath: path1).resolvingSymlinksInPath().path
            bundlePaths.insert(path1)
            bundlePaths.insert(path2)
            bundlePaths.insert(realPath)

            if !app.bundleID.isEmpty {
                bundleIDs.insert(app.bundleID)
            }

            if let bundle = Bundle(url: URL(fileURLWithPath: realPath)),
               let mainExec = bundle.executablePath {
                let normExec = normalizeFirmlinkPath(
                    URL(fileURLWithPath: mainExec).resolvingSymlinksInPath().path
                )
                mainExecPaths.insert(normExec)
            } else if let execFile = app.execFile, !execFile.isEmpty {
                let fallbackExec = (realPath as NSString).appendingPathComponent("Contents/MacOS/\(execFile)")
                let normFallback = normalizeFirmlinkPath(
                    URL(fileURLWithPath: fallbackExec).resolvingSymlinksInPath().path
                )
                mainExecPaths.insert(normFallback)
            }

            let resolvedCDHash = app.cdhash ?? cdHash(for: path1)
            if let hash = resolvedCDHash, !hash.isEmpty {
                cdhashes.insert(hash.lowercased())
            }
        }

        return ExtractedAppRules(
            cdhashes: cdhashes,
            bundlePaths: bundlePaths,
            bundleIDs: bundleIDs,
            mainExecPaths: mainExecPaths
        )
    }

    func startConfigMonitoring() {
        if DispatchQueue.getSpecific(key: ESManager.backgroundQueueKey) == nil {
            backgroundProcessingQueue.sync {
                self.startConfigMonitoringOnQueue()
            }
        } else {
            startConfigMonitoringOnQueue()
        }
    }

    private func startConfigMonitoringOnQueue() {
        for (_, source) in configMonitorSources {
            source.cancel()
        }
        configMonitorSources.removeAll()

        let baseDir = activeBaseConfigDirectoryURL.path
        guard FileManager.default.fileExists(atPath: baseDir) else {
            Logfile.endpointSecurity.error(
                "[ESConfig] Base config directory does not exist: \(baseDir, privacy: .public)"
            )
            backgroundProcessingQueue.asyncAfter(deadline: .now() + 5) { [weak self] in
                self?.startConfigMonitoring()
            }
            return
        }

        // 1. Monitor base directory for new/deleted UID directories
        monitorDirectory(at: baseDir, isBase: true)

        // 2. Monitor each existing UID subdirectory for config changes
        do {
            let subpaths = try FileManager.default.contentsOfDirectory(atPath: baseDir)
            for item in subpaths where uid_t(item) != nil {
                let userDirPath = (baseDir as NSString).appendingPathComponent(item)
                monitorDirectory(at: userDirPath, isBase: false)
            }
        } catch {
            Logfile.endpointSecurity.warning(
                "[ESConfig] Failed to list base directory: \(error.localizedDescription, privacy: .public)"
            )
        }

        let watchedSubdirs = max(0, self.configMonitorSources.count - 1)
        Logfile.endpointSecurity.info(
            """
            [ESConfig] Started monitoring base and \(watchedSubdirs, privacy: .public) \
            UID subdirectories.
            """
        )
    }

    private func monitorDirectory(at path: String, isBase: Bool) {
        let fileDescriptor = open(path, O_EVTONLY)
        guard fileDescriptor != -1 else {
            Logfile.endpointSecurity.error(
                "[ESConfig] Failed to open directory for monitoring: \(path, privacy: .public)"
            )
            return
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fileDescriptor,
            eventMask: [.write],
            queue: backgroundProcessingQueue
        )

        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.scheduleDebouncedConfigReload(refreshMonitors: isBase)
        }

        source.setCancelHandler {
            close(fileDescriptor)
        }

        configMonitorSources[path] = source
        source.resume()
    }

    private func scheduleDebouncedConfigReload(refreshMonitors: Bool) {
        pendingRefreshMonitors = pendingRefreshMonitors || refreshMonitors
        configDebounceTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: backgroundProcessingQueue)
        timer.schedule(deadline: .now() + 0.05)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let shouldRefreshMonitors = self.pendingRefreshMonitors
            self.pendingRefreshMonitors = false
            Logfile.endpointSecurity.debug("[ESConfig] Config directory change detected, reloading config...")
            self.loadInitialConfigSync()
            if shouldRefreshMonitors {
                self.startConfigMonitoring()
            }
            timer.cancel()
        }
        timer.resume()
        configDebounceTimer = timer
    }

    // MARK: - Language Configuration

    // Force the extension process to use a specific language.
    @objc func updateLanguage(to code: String) {
        guard isCurrentConnectionAuthenticated() else {
            Logfile.endpointSecurity.error("[ESConfig] Unauthorized call to updateLanguage")
            return
        }
        stateLock.withLock {
            self.rawCurrentLanguage = code
            if !self.isTesting {
                UserDefaults.standard.set([code], forKey: "AppleLanguages")
            }
            Logfile.endpointSecurity.debug("[ESConfig] ES process language updated to: \(code, privacy: .public)")
        }
    }
}
