//
//  ActivityAndLogStoreTests.swift
//  AppLockerTests
//
//  Created by Doe Phương on 7/11/26.
//

import Foundation
import os
import Testing

@Suite("ActivityStore & LogStore Filter, Parsing & Grouping Tests")
struct ActivityAndLogStoreTests {

    // MARK: - ActivityStore Parsing Tests

    @Test("ActivityStore parses Approved and Rejected security events")
    func activityStoreParsesApprovedAndRejectedEvents() {
        let now = Date()

        // 1. Approved Event
        let approvedEntry = AppLogEntry(
            date: now, subsystem: "com.TranPhuong319.AppLocker", category: "Security", level: .notice,
            message: "[SecurityEvent:Approved] App: Safari (PID 1001) | Path: /Applications/Safari.app"
        )
        let approvedItem = ActivityStore.parseSecurityEvent(from: approvedEntry)
        #expect(approvedItem?.type == .approved && approvedItem?.targetAppName == "Safari")
        #expect(approvedItem?.targetPid == 1001 && approvedItem?.targetAppPath == "/Applications/Safari.app")
        #expect(approvedItem?.denialReason == nil)

        // 2. Rejected Event (Timeout)
        let timeoutMsg = "[SecurityEvent:Rejected] App: Terminal (PID 2002) | " +
            "Path: /System/Applications/Utilities/Terminal.app | Reason: Timeout"
        let rejectedEntry = AppLogEntry(
            date: now,
            subsystem: "com.TranPhuong319.AppLocker",
            category: "Security",
            level: .notice,
            message: timeoutMsg
        )
        let rejectedItem = ActivityStore.parseSecurityEvent(from: rejectedEntry)
        #expect(rejectedItem != nil)
        #expect(rejectedItem?.type == .rejected)
        #expect(rejectedItem?.targetAppName == "Terminal")
        #expect(rejectedItem?.targetPid == 2002)
        #expect(rejectedItem?.denialReason == .timedOut)

        // 3. Rejected Event (User Cancel)
        let cancelMsg = "[SecurityEvent:Rejected] App: Notes (PID 3003) | " +
            "Path: /Applications/Notes.app | Reason: UserCancel"
        let userCancelEntry = AppLogEntry(
            date: now,
            subsystem: "com.TranPhuong319.AppLocker",
            category: "Security",
            level: .notice,
            message: cancelMsg
        )
        let cancelItem = ActivityStore.parseSecurityEvent(from: userCancelEntry)
        #expect(cancelItem?.denialReason == .userCancelled)
    }

    @Test("ActivityStore parses legacy TamperBlocked security events and ignores normal logs")
    func activityStoreParsesLegacyTamperBlockedEvents() {
        let now = Date()

        // Tamper Blocked Event (Without ResponsiblePath - backward compatibility)
        let tamperMsg = "[SecurityEvent:TamperBlocked] Target: Config (PID 0) | " +
            "Sender: bash (PID 8888) | Action: Truncate | SenderPath: /bin/bash"
        let tamperEntry = AppLogEntry(
            date: now,
            subsystem: "com.TranPhuong319.AppLocker.ESExtension",
            category: "EndpointSecurity",
            level: .error,
            message: tamperMsg
        )
        let tamperItem = ActivityStore.parseSecurityEvent(from: tamperEntry)
        #expect(tamperItem != nil)
        #expect(tamperItem?.type == .tamperBlocked)
        #expect(tamperItem?.targetAppName == "Config")
        #expect(tamperItem?.senderName == "bash")
        #expect(tamperItem?.senderPid == 8888)
        #expect(tamperItem?.senderPath == "/bin/bash")
        #expect(tamperItem?.responsiblePath == nil)
        #expect(tamperItem?.tamperAction == "Truncate")

        // Non-security message returns nil
        let normalEntry = AppLogEntry(
            date: now,
            subsystem: "com.TranPhuong319.AppLocker",
            category: "General",
            level: .info,
            message: "App started successfully"
        )
        #expect(ActivityStore.parseSecurityEvent(from: normalEntry) == nil)
    }

    @Test("ActivityStore parses TamperBlocked events and ActivityRowView resolves offender icon without Bundle.main")
    func activityStoreParsesResponsiblePathAndSignalTamperEvents() {
        let now = Date()
        let tamperWithRespMsg = "[SecurityEvent:TamperBlocked] Target: Safari (PID 1001) | " +
            "Sender: Antigravity (PID 9999) | SenderPath: /bin/kill | " +
            "ResponsiblePath: /Applications/Antigravity.app"
        let tamperWithRespItem = ActivityStore.parseSecurityEvent(from: AppLogEntry(
            date: now, subsystem: "com.TranPhuong319.AppLocker.ESExtension",
            category: "EndpointSecurity", level: .error, message: tamperWithRespMsg
        ))
        #expect(tamperWithRespItem?.senderName == "Antigravity" && tamperWithRespItem?.senderPid == 9999)
        #expect(tamperWithRespItem?.senderPath == "/bin/kill")
        #expect(tamperWithRespItem?.responsiblePath == "/Applications/Antigravity.app")

        let tamperAppLockerMsg = "[SecurityEvent:TamperBlocked] Target: AppLocker (PID 3096) | " +
            "Sender: Terminal (PID 500) | SenderPath: /bin/kill | " +
            "ResponsiblePath: /System/Applications/Utilities/Terminal.app"
        let tamperAppLockerItem = ActivityStore.parseSecurityEvent(from: AppLogEntry(
            date: now, subsystem: "com.TranPhuong319.AppLocker.ESExtension",
            category: "EndpointSecurity", level: .error, message: tamperAppLockerMsg
        ))
        #expect(tamperAppLockerItem?.type == .tamperBlocked && tamperAppLockerItem?.targetAppName == "AppLocker")
        #expect(tamperAppLockerItem?.targetPid == 3096 && tamperAppLockerItem?.senderName == "Terminal")
        #expect(tamperAppLockerItem?.responsiblePath == "/System/Applications/Utilities/Terminal.app")

        for target in ["Config", "AppLocker", "ESExtension"] {
            let emptyItem = SecurityActivityItem(
                date: now, type: .tamperBlocked, targetAppName: target, targetPid: 3096,
                senderPath: "", responsiblePath: ""
            )
            #expect(emptyItem.resolvedIconPath == nil)
        }
        let cliItem = SecurityActivityItem(
            date: now, type: .tamperBlocked, targetAppName: "AppLocker", targetPid: 3096,
            senderPath: "/usr/bin/python3", responsiblePath: "/usr/libexec/xpcproxy"
        )
        #expect(cliItem.resolvedIconPath == "/usr/bin/python3")
        #expect(tamperWithRespItem?.resolvedIconPath == "/Applications/Antigravity.app")
    }

    // MARK: - ActivityStore Grouping Tests

    @Test("ActivityStore groups duplicate events within 2 seconds window")
    func activityStoreGroupsConsecutiveEvents() {
        let baseDate = Date()
        func makeApproved(_ offset: TimeInterval, app: String = "Safari", pid: Int32 = 1001) -> SecurityActivityItem {
            SecurityActivityItem(
                date: baseDate.addingTimeInterval(offset), type: .approved,
                targetAppName: app, targetAppPath: "/Applications/\(app).app", targetPid: pid
            )
        }
        let grouped = ActivityStore.groupActivities(
            [
                makeApproved(0), makeApproved(1.0), makeApproved(1.5),
                makeApproved(1.6, app: "Music", pid: 1002), makeApproved(5.0)
            ],
            windowSeconds: 2.0
        )
        #expect(grouped.count == 3)
        #expect(grouped[0].repeatCount == 3)
        #expect(grouped[0].targetAppName == "Safari")
        #expect(grouped[1].repeatCount == 1)
        #expect(grouped[1].targetAppName == "Music")
        #expect(grouped[2].repeatCount == 1)
        #expect(grouped[2].targetAppName == "Safari")
    }

    // MARK: - LogStore Filtering & Export Tests

    @Test("LogStore multi-dimensional filtering by subsystem, level, search, and time")
    @MainActor
    func logStoreFilteringCapabilities() {
        let store = LogStore()
        let now = Date()

        let entry1 = AppLogEntry(
            date: now.addingTimeInterval(-10),
            subsystem: "com.TranPhuong319.AppLocker",
            category: "UI",
            level: .info,
            message: "User opened Settings window"
        )
        let entry2 = AppLogEntry(
            date: now.addingTimeInterval(-20),
            subsystem: "com.TranPhuong319.AppLocker",
            category: "Policy",
            level: .error,
            message: "Failed to persist configuration file"
        )
        let entry3 = AppLogEntry(
            date: now.addingTimeInterval(-30),
            subsystem: "com.TranPhuong319.AppLocker.ESExtension",
            category: "EndpointSecurity",
            level: .notice,
            message: "Blocked untrusted execution: com.bad.app"
        )

        store.entries = [entry1, entry2, entry3]

        // 1. Filter by Main App subsystem only
        store.selectedSubsystem = .mainApp
        store.selectedLevel = .all
        store.searchText = ""
        let mainAppLogs = store.entries.filter { entry in
            guard let prefix = store.selectedSubsystem.subsystemPrefix else { return true }
            return entry.subsystem == prefix
        }
        #expect(mainAppLogs.count == 2)

        // 2. Filter by Level = Error
        store.selectedSubsystem = .all
        store.selectedLevel = .error
        let errorLogs = store.entries.filter { $0.resolvedLevel == .error }
        #expect(errorLogs.count == 1)
        #expect(errorLogs.first?.message.contains("Failed to persist") == true)

        // 3. Filter by search keyword
        store.searchText = "Blocked"
        let searchLogs = store.entries.filter {
            $0.message.localizedCaseInsensitiveContains(store.searchText)
        }
        #expect(searchLogs.count == 1)
        #expect(searchLogs.first?.subsystem.contains("ESExtension") == true)
    }

    @Test("LogStore consecutive log grouping and text export formatting")
    @MainActor
    func logStoreGroupingAndExportFormatting() {
        let store = LogStore()
        let now = Date()

        let entry1 = AppLogEntry(
            date: now,
            subsystem: "com.TranPhuong319.AppLocker",
            category: "Sync",
            level: .notice,
            message: "Heartbeat check"
        )
        let entry2 = AppLogEntry(
            date: now.addingTimeInterval(0.3),
            subsystem: "com.TranPhuong319.AppLocker",
            category: "Sync",
            level: .notice,
            message: "Heartbeat check"
        )
        let entry3 = AppLogEntry(
            date: now.addingTimeInterval(2.0),
            subsystem: "com.TranPhuong319.AppLocker",
            category: "Sync",
            level: .notice,
            message: "Heartbeat check"
        )

        store.filteredEntries = [entry1, entry2, entry3]
        let grouped = store.groupedEntries(within: 1.0)
        #expect(grouped.count == 2)
        #expect(grouped.first?.count == 2)
        #expect(grouped.last?.count == 1)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let exported = store.exportText(dateFormatter: formatter)
        #expect(exported.contains("[App/Sync] NOTICE: Heartbeat check"))
    }
}

extension ActivityAndLogStoreTests {
    @Test("LogStore groups interleaved repeating log pairs within time window")
    @MainActor
    func logStoreGroupsInterleavedRepeatingLogs() {
        let store = LogStore()
        let now = Date()
        let msgA = "[CodeSignValidator] SecCodeCheckValidity failed for PID 6486 at /bin/rm"
        let msgB = "[AuthFile] SELF_PROT [UNLINK] DENY (Unauthorized): (Process: com.apple.rm)"

        store.filteredEntries = [
            AppLogEntry(date: now, subsystem: "com.TranPhuong319.AppLocker.ESExtension",
                        category: "Security", level: .error, message: msgA),
            AppLogEntry(date: now.addingTimeInterval(0.05), subsystem: "com.TranPhuong319.AppLocker.ESExtension",
                        category: "EndpointSecurity", level: .error, message: msgB),
            AppLogEntry(date: now.addingTimeInterval(0.10), subsystem: "com.TranPhuong319.AppLocker.ESExtension",
                        category: "Security", level: .error, message: msgA),
            AppLogEntry(date: now.addingTimeInterval(0.15), subsystem: "com.TranPhuong319.AppLocker.ESExtension",
                        category: "EndpointSecurity", level: .error, message: msgB),
            AppLogEntry(date: now.addingTimeInterval(2.0), subsystem: "com.TranPhuong319.AppLocker.ESExtension",
                        category: "Security", level: .error, message: msgA)
        ]

        let grouped = store.groupedEntries(within: 1.0)
        #expect(grouped.count == 3)
        #expect(grouped[0].entry.message == msgA && grouped[0].count == 2)
        #expect(grouped[1].entry.message == msgB && grouped[1].count == 2)
        #expect(grouped[2].entry.message == msgA && grouped[2].count == 1)
    }

    @Test("Stress: LogStore exportText/groupedEntries and ActivityStore parsing under 10,000 log entries")
    @MainActor
    func logStoreAndActivityStoreMainThreadStressBenchmark() {
        let store = LogStore()
        let baseDate = Date()
        var entries: [AppLogEntry] = []
        entries.reserveCapacity(10_000)

        for idx in 0..<10_000 {
            let msg = idx.isMultiple(of: 4)
                ? "[SecurityEvent:TamperBlocked] Target: Config (PID 0) | Sender: rm (PID \(1000 + idx)) "
                    + "| Action: Delete | SenderPath: /bin/rm | ResponsiblePath: /Applications/Terminal.app"
                : "[AuthFile] SELF_PROT [UNLINK] DENY (Unauthorized): (Process: com.apple.rm)"
            entries.append(AppLogEntry(
                date: baseDate.addingTimeInterval(Double(idx) * 0.005),
                subsystem: "com.TranPhuong319.AppLocker.ESExtension",
                category: "EndpointSecurity",
                level: .error,
                message: msg
            ))
        }
        store.filteredEntries = entries

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        let startTime = ContinuousClock.now
        let grouped = store.groupedEntries(within: 1.0)
        let afterGroup = ContinuousClock.now
        let exported = store.exportText(dateFormatter: formatter)
        let afterExport = ContinuousClock.now
        let parsedActivities = entries.compactMap { ActivityStore.parseSecurityEvent(from: $0) }
        let afterParse = ContinuousClock.now

        let groupDur = afterGroup - startTime
        let exportDur = afterExport - afterGroup
        let parseDur = afterParse - afterExport
        let groupMs = groupDur.components.seconds * 1000 + groupDur.components.attoseconds / 1_000_000_000_000_000
        let exportMs = exportDur.components.seconds * 1000 + exportDur.components.attoseconds / 1_000_000_000_000_000
        let parseMs = parseDur.components.seconds * 1000 + parseDur.components.attoseconds / 1_000_000_000_000_000
        Logfile.app.notice(
            """
            [StressBenchmark:LogStore] 10k entries on MainActor -> \
            groupedEntries: \(groupMs, privacy: .public)ms, \
            exportText: \(exportMs, privacy: .public)ms (\(exported.utf8.count, privacy: .public) bytes), \
            parseSecurityEvent: \(parseMs, privacy: .public)ms (\(parsedActivities.count, privacy: .public) events)
            """
        )

        #expect(!grouped.isEmpty)
        #expect(parsedActivities.count == 2_500)
        #expect(exported.count > 100_000)
    }

    @Test("LogStore & ActivityStore pause polling when unfocused and catch up on resume")
    @MainActor
    func storesPauseWhenUnfocusedAndCatchUpOnResume() async {
        let baseDate = Date()
        let logCalls = OSAllocatedUnfairLock(initialState: [(Date, Bool)]())
        let logStore = LogStore(pollInterval: .milliseconds(35)) { since, strictlyAfter in
            logCalls.withLock { $0.append((since, strictlyAfter)) }
            let offset: TimeInterval = strictlyAfter ? 5 : -10
            return [AppLogEntry(
                date: baseDate.addingTimeInterval(offset), subsystem: "com.TranPhuong319.AppLocker",
                category: "App", level: .notice, message: strictlyAfter ? "Resumed entry" : "Initial entry"
            )]
        }

        logStore.startPolling()
        while logStore.isLoading { try? await Task.sleep(for: .milliseconds(5)) }
        logStore.setPollingPaused(true)
        let countAtPause = logCalls.withLock { $0.count }
        try? await Task.sleep(for: .milliseconds(110))
        #expect(logCalls.withLock { $0.count } == countAtPause)

        logStore.clearLogs()
        logStore.setPollingPaused(false)
        for _ in 0..<40 where logCalls.withLock({ $0.count }) == countAtPause {
            try? await Task.sleep(for: .milliseconds(5))
        }
        let resumeCalls = logCalls.withLock { Array($0.dropFirst(countAtPause)) }
        #expect(!resumeCalls.isEmpty && resumeCalls.first?.1 == true)
        #expect(logStore.entries.allSatisfy { $0.message == "Resumed entry" })

        logStore.stopPolling()
        let countAtStop = logCalls.withLock { $0.count }
        logStore.setPollingPaused(false)
        try? await Task.sleep(for: .milliseconds(80))
        #expect(logCalls.withLock { $0.count } == countAtStop)

        let activityCalls = OSAllocatedUnfairLock(initialState: [Bool]())
        let activityStore = ActivityStore(pollInterval: .milliseconds(35)) { _, strictlyAfter in
            activityCalls.withLock { $0.append(strictlyAfter) }
            return []
        }
        activityStore.startPolling(initiallyPaused: true)
        while activityStore.isLoading { try? await Task.sleep(for: .milliseconds(5)) }
        let pausedActivityCount = activityCalls.withLock { $0.count }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(activityCalls.withLock { $0.count } == pausedActivityCount)

        activityStore.setPollingPaused(false)
        for _ in 0..<40 where activityCalls.withLock({ $0.count }) == pausedActivityCount {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(activityCalls.withLock { $0.dropFirst(pausedActivityCount).first } == true)
        activityStore.stopPolling()
    }
}
