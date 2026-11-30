//
//  ESManager.swift
//  AppLocker
//
//  Created by Doe Phương on 29/12/25.
//

import Darwin
import EndpointSecurity
import Foundation
import os

final class ESManager: NSObject, @unchecked Sendable {
    var authorizer: ESAuthorizer?
    var tamper: ESTamper?
    let isTesting: Bool
    var customBaseConfigDirectoryURL: URL?
    var lastKickstartedUID: uid_t?
    var guardianWatchdogDelay: Duration = .seconds(10)
    #if DEBUG
    var customConnectionValidator: (@Sendable (NSXPCConnection) -> Bool)?
    var telephonySignatureValidator: (@Sendable (String) -> Bool)?
    var guardianAgentRestarter: (@Sendable (uid_t) -> Void)?
    #endif

    // MARK: - State
    let stateLock = OSAllocatedUnfairLock()
    var lockedCDHashes: [uid_t: Set<String>] = [:]
    var lockedBundlePaths: [uid_t: Set<String>] = [:]
    var lockedBundleIDs: [uid_t: Set<String>] = [:]
    var lockedMainExecPaths: [uid_t: Set<String>] = [:]
    var protectedDynamicAppBundlePaths: Set<String> = []
    var allowIncomingCallsByUID: [uid_t: Bool] = [:]
    var isIncomingCallActive: Bool = false
    var rawCurrentLanguage: String = Locale.preferredLanguages.first ?? "en"
    var configMonitorSources: [String: DispatchSourceFileSystemObject] = [:]
    var configDebounceTimer: DispatchSourceTimer?
    #if DEBUG
    private var _isDebugTamperBypassed = false
    private var debugTamperBypassToken: Int32 = NOTIFY_TOKEN_INVALID
    private var debugTamperRestoreToken: Int32 = NOTIFY_TOKEN_INVALID
    #endif

    struct BlockedNotification: Sendable {
        let name: String
        let path: String
        let cdhash: String
        let parentPid: pid_t
        let uid: uid_t
        let signingID: String
        let targetPid: pid_t
    }

    struct PendingProcessRecord: Sendable {
        let token: audit_token_t
        let notification: BlockedNotification
        var registeredAt: ContinuousClock.Instant
    }

    let pendingPIDLock = OSAllocatedUnfairLock()
    var pendingVerificationProcesses: [pid_t: PendingProcessRecord] = [:]

    struct XPCConn: @unchecked Sendable, Equatable {
        let connection: NSXPCConnection
        let uid: uid_t
        static func == (lhs: XPCConn, rhs: XPCConn) -> Bool {
            lhs.connection === rhs.connection
        }
    }

    // MARK: - Locks and Queues
    let xpcConnectionLock = OSAllocatedUnfairLock()
    var listener: NSXPCListener?
    var activeConnections: [XPCConn] = []
    var authenticatedConnections: Set<ObjectIdentifier> = []
    var authenticatedMainAppPID: pid_t?
    var authenticatedMainAppPIDVersion: Int32?
    var lastKnownMainAppPID: pid_t?
    var lastKnownMainAppPIDVersion: Int32?
    var activeUserUID: uid_t?
    let processIDLock = OSAllocatedUnfairLock()
    static let backgroundQueueKey = DispatchSpecificKey<UInt8>()
    let backgroundProcessingQueue: DispatchQueue = {
        let queue = DispatchQueue(
            label: "endpoint-security.com.TranPhuong319.AppLocker.ESExtension.bg",
            qos: .userInitiated
        )
        queue.setSpecific(key: ESManager.backgroundQueueKey, value: 1)
        return queue
    }()

    /// Queue chuyên dụng cho xử lý AUTH events (CONCURRENT cho burst throughput)
    let authorizationProcessingQueue = DispatchQueue(
        label: "endpoint-security.com.TranPhuong319.AppLocker.ESExtension.auth",
        qos: .userInteractive,
        attributes: .concurrent)

    /// Queue riêng cho emergency timer (serial, high priority) - KHÔNG BAO GIỜ bị block
    let emergencyTimerQueue = DispatchQueue(
        label: "endpoint-security.com.TranPhuong319.AppLocker.ESExtension.emergency",
        qos: .userInteractive)

    convenience override init() {
        self.init(isTesting: false)
    }

    init(isTesting: Bool, baseConfigDirectoryURL: URL? = nil) {
        self.isTesting = isTesting
        self.customBaseConfigDirectoryURL = baseConfigDirectoryURL
        super.init()

        guard !isTesting else {
            return
        }

        Logfile.endpointSecurity.info("[ESManager] Initializing Endpoint Security manager...")

        // 1. Setup Clients
        let authorizer = ESAuthorizer()
        let tamper = ESTamper()

        authorizer.manager = self
        tamper.manager = self

        self.authorizer = authorizer
        self.tamper = tamper

        // 2. Start Clients (Calls createClient -> MuteSelf internally)
        if authorizer.start() && tamper.start() {
            Logfile.endpointSecurity.info("[ESManager] Modular ES Clients created and self-muted.")

            // 3. Setup Listener (Ready for connections)
            setupMachListener()
            #if DEBUG
            setupDebugTamperNotifications()
            #endif

            // 5. Initial Config & Monitoring
            loadInitialConfigSync()
            startConfigMonitoring()

            // 6. Enable (Subscribe)
            // Now safe to receive events
            authorizer.enable()
            tamper.enable()

            // 7. Start Fail-Closed Watchdog for pending processes
            startPendingProcessesWatchdog()

            Logfile.endpointSecurity.notice("[ESManager] Modular ES Clients enabled and active.")

        } else {
            Logfile.endpointSecurity.error("[ESManager] Failed to start modular ES Clients.")
        }
    }

    deinit {
        #if DEBUG
        if debugTamperBypassToken != NOTIFY_TOKEN_INVALID {
            notify_cancel(debugTamperBypassToken)
        }
        if debugTamperRestoreToken != NOTIFY_TOKEN_INVALID {
            notify_cancel(debugTamperRestoreToken)
        }
        #endif
        for (_, source) in configMonitorSources {
            source.cancel()
        }
        configDebounceTimer?.cancel()
        authorizer = nil
        tamper = nil
    }

    func isCurrentConnectionAuthenticated() -> Bool {
        guard let connection = NSXPCConnection.current() else { return false }
        let connID = ObjectIdentifier(connection)

        // 1. Connection must have passed initial cryptographic handshake
        let isKnown = xpcConnectionLock.withLock { authenticatedConnections.contains(connID) }
        guard isKnown else { return false }

        // 2. Fast-Path Audit Token & PID/PIDVersion Match (Anti-PID Recycling & Port Hijacking)
        let token = connection.auditToken
        let callerPID = audit_token_to_pid(token)
        let callerPIDVersion = audit_token_to_pidversion(token)

        return processIDLock.withLock {
            guard let expectedPID = self.authenticatedMainAppPID,
                  let expectedVersion = self.authenticatedMainAppPIDVersion else {
                return false
            }
            return callerPID == expectedPID && callerPIDVersion == expectedVersion
        }
    }

    func allowConfigAccess(
        _ processID: Int32,
        withReply reply: @escaping (Bool) -> Void
    ) {
        // Handshake only. Muting handled by cacheMainAppPID on connection accept.
        guard isCurrentConnectionAuthenticated() else {
            reply(false)
            return
        }
        Logfile.endpointSecurity.debug(
            "[ESManager] Handshake/ConfigAccess requested for PID \(processID, privacy: .public)"
        )
        reply(true)
    }

    func isMainAppTarget(targetPid: pid_t, targetToken: audit_token_t) -> Bool {
        processIDLock.withLock {
            guard let authPID = self.authenticatedMainAppPID, targetPid == authPID else {
                return false
            }
            if let expectedVersion = self.authenticatedMainAppPIDVersion {
                let currentVersion = audit_token_to_pidversion(targetToken)
                guard expectedVersion == currentVersion else { return false }
            }
            return true
        }
    }

    func cacheMainAppPID(from connection: NSXPCConnection) {
        let processID = pid_t(connection.processIdentifier)
        var auditToken = connection.auditToken
        let pidVersion = audit_token_to_pidversion(auditToken)
        processIDLock.withLock {
            self.authenticatedMainAppPID = processID
            self.authenticatedMainAppPIDVersion = pidVersion
            self.lastKnownMainAppPID = processID
            self.lastKnownMainAppPIDVersion = pidVersion
        }

        let userUID = audit_token_to_euid(auditToken)
        stateLock.withLock {
            self.activeUserUID = userUID
        }

        registerDynamicAppBundlePathIfNeeded(for: processID)

        // Critical: Mute AppLocker immediately to prevent deadlock on Config IO
        muteAppLockerProcess(&auditToken)
    }

    func registerDynamicAppBundlePathIfNeeded(for processID: pid_t) {
        let execPath = CodeSignatureValidator.executablePath(for: processID)
        guard execPath.hasPrefix("/") else { return }
        let rawBundle = URL(fileURLWithPath: execPath).enclosingAppBundleURL.path
        let bundlePath = normalizeFirmlinkPath((rawBundle as NSString).standardizingPath)
        guard bundlePath.hasPrefix("/Applications/"),
              bundlePath.hasSuffix(".app"),
              bundlePath != "/Applications/AppLocker.app" else {
            return
        }
        let inserted = stateLock.withLock {
            protectedDynamicAppBundlePaths.insert(bundlePath).inserted
        }
        if inserted {
            tamper?.addAllowlistPath(bundlePath)
        }
    }

    // MARK: - Muting Logic

    func muteAppLockerProcess(_ token: UnsafePointer<audit_token_t>) {
        guard let client = authorizer?.client else { return }

        // Mute for Authorizer
        if es_mute_process(client, token) == ES_RETURN_SUCCESS {
            Logfile.endpointSecurity.debug("[ESManager] Muted AppLocker PID (Authorizer): Success")
        } else {
            Logfile.endpointSecurity.error("[ESManager] Mute AppLocker PID (Authorizer): Failed")
        }

        // Note: Do NOT mute AppLocker on `tamper` client so `ESTamper` can enforce per-UID directory isolation
        // inside `/Users/Shared/AppLocker/<UID>` even when directories have 0o777 permissions.
    }

    static func auditToken(forTask task: mach_port_name_t) -> audit_token_t? {
        var token = audit_token_t()
        var size = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size)

        let kernResult = withUnsafeMutablePointer(to: &token) { tokenPtr in
            tokenPtr.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { intPtr in
                task_info(task, task_flavor_t(TASK_AUDIT_TOKEN), intPtr, &size)
            }
        }

        return kernResult == KERN_SUCCESS ? token : nil
    }

    static func selfAuditToken() -> audit_token_t? {
        auditToken(forTask: mach_task_self_)
    }

    static func auditToken(for pid: pid_t) -> audit_token_t? {
        guard pid > 0 else { return nil }
        var task: mach_port_name_t = 0
        let kernReturn = task_name_for_pid(mach_task_self_, pid, &task)
        guard kernReturn == KERN_SUCCESS else { return nil }
        defer { mach_port_deallocate(mach_task_self_, task) }
        return auditToken(forTask: task)
    }

    // MARK: - Time Utilities
    private static let timebaseInfo: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    static func machTimeToNanos(_ machTime: UInt64) -> UInt64 {
        machTime * UInt64(timebaseInfo.numer) / UInt64(timebaseInfo.denom)
    }
}

extension ESManager {
    func isMainAppProcess(_ process: UnsafePointer<es_process_t>) -> Bool {
        isMainAppAuditToken(process.pointee.audit_token)
    }

    func isMainAppAuditToken(_ token: audit_token_t) -> Bool {
        let processPid = audit_token_to_pid(token)
        let processVersion = audit_token_to_pidversion(token)
        return processIDLock.withLock {
            if let authPID = authenticatedMainAppPID, processPid == authPID {
                return authenticatedMainAppPIDVersion.map { $0 == processVersion } ?? true
            }
            if let lastPID = lastKnownMainAppPID, processPid == lastPID {
                return lastKnownMainAppPIDVersion.map { $0 == processVersion } ?? true
            }
            return false
        }
    }
}

#if DEBUG
extension ESManager {
    static let debugTamperBypassNotification = "com.TranPhuong319.AppLocker.ESExtension.debug.tamper.bypass"
    static let debugTamperRestoreNotification = "com.TranPhuong319.AppLocker.ESExtension.debug.tamper.restore"

    var isDebugTamperBypassed: Bool {
        stateLock.withLock { _isDebugTamperBypassed }
    }

    func setDebugTamperBypassed(_ bypassed: Bool) {
        stateLock.withLock {
            _isDebugTamperBypassed = bypassed
        }
        Logfile.endpointSecurity.notice("[DebugTamper] Tamper bypass set to \(bypassed, privacy: .public)")
    }

    func setupDebugTamperNotifications() {
        let bypassStatus = notify_register_dispatch(
            Self.debugTamperBypassNotification,
            &debugTamperBypassToken,
            backgroundProcessingQueue
        ) { [weak self] _ in
            self?.setDebugTamperBypassed(true)
        }
        let restoreStatus = notify_register_dispatch(
            Self.debugTamperRestoreNotification,
            &debugTamperRestoreToken,
            backgroundProcessingQueue
        ) { [weak self] _ in
            self?.setDebugTamperBypassed(false)
        }
        if bypassStatus != NOTIFY_STATUS_OK || restoreStatus != NOTIFY_STATUS_OK {
            Logfile.endpointSecurity.error(
                """
                [DebugTamper] Failed to register Darwin notifications \
                (bypass=\(bypassStatus, privacy: .public), restore=\(restoreStatus, privacy: .public))
                """
            )
        } else {
            Logfile.endpointSecurity.debug("[DebugTamper] Darwin notification listeners registered")
        }
    }
}
#endif
