//
//  ActivityStore.swift
//  AppLocker
//
//  Created by Doe Phương on 27/10/26.
//

import Foundation
import Observation
import OSLog
import SwiftUI

// MARK: - Activity Store

@Observable
@MainActor
final class ActivityStore {
    private static let maxItems = 2_000

    var rawItems: [SecurityActivityItem] = []
    var items: [SecurityActivityItem] = []
    var isLoading: Bool = true
    var errorMessage: String?

    var searchText: String = "" {
        didSet {
            guard oldValue != searchText else { return }
            scheduleRefilter(debounceMs: 150)
        }
    }

    var selectedTimeRange: LogTimeRange = .currentSession {
        didSet {
            guard !isApplyingConfiguration, oldValue != selectedTimeRange else { return }
            reload()
        }
    }

    private var clearedBeforeDate: Date?
    private var lastScannedLogDate: Date?
    private var isApplyingConfiguration = false
    private var filterGeneration: UInt64 = 0
    private let polling: LogPollingCoordinator
    private let logQuery: (@Sendable (Date, Bool) async throws -> [AppLogEntry])?

    init(
        timeRange: LogTimeRange = .currentSession,
        pollInterval: Duration = .seconds(3),
        logQuery: (@Sendable (Date, Bool) async throws -> [AppLogEntry])? = nil
    ) {
        self.selectedTimeRange = timeRange
        self.polling = LogPollingCoordinator(pollInterval: pollInterval)
        self.logQuery = logQuery
    }

    func startPolling(initiallyPaused: Bool = false, timeRange: LogTimeRange? = nil) {
        isApplyingConfiguration = true
        if let timeRange { selectedTimeRange = timeRange }
        isApplyingConfiguration = false

        clearedBeforeDate = nil
        lastScannedLogDate = nil
        polling.startPolling(
            initiallyPaused: initiallyPaused,
            onInitialLoad: { [weak self] in
                await self?.fetchActivities()
            },
            onPollTick: { [weak self] in
                await self?.fetchLatest()
            }
        )
    }

    func setPollingPaused(_ paused: Bool) {
        polling.setPollingPaused(paused)
    }

    func stopPolling() {
        polling.stopPolling()
    }

    func reload() {
        clearedBeforeDate = nil
        lastScannedLogDate = nil
        polling.reload { [weak self] in
            await self?.fetchActivities()
        }
    }

    func clearLogs() {
        let now = Date()
        clearedBeforeDate = now
        lastScannedLogDate = now
        rawItems.removeAll()
        items.removeAll()
    }

    func scheduleRefilter(debounceMs: UInt64 = 0) {
        polling.scheduleRefilter(debounceMs: debounceMs) { [weak self] in
            await self?.applyFilters()
        }
    }

    // MARK: - Private Fetching & Filtering

    private func queryActivities(since: Date, strictlyAfter: Bool) async throws -> [SecurityActivityItem] {
        let logEntries = if let logQuery {
            try await logQuery(since, strictlyAfter)
        } else {
            try await LogReader.shared.query(since: since, strictlyAfter: strictlyAfter)
        }
        if let latest = logEntries.last?.date {
            lastScannedLogDate = max(lastScannedLogDate ?? .distantPast, latest)
        }
        return await Task.detached(priority: .userInitiated) {
            logEntries.compactMap { Self.parseSecurityEvent(from: $0) }
        }.value
    }

    private func fetchActivities() async {
        isLoading = true
        errorMessage = nil
        let since = selectedTimeRange.since

        do {
            let parsed = try await queryActivities(since: since, strictlyAfter: false)
            guard !Task.isCancelled else { return }
            if lastScannedLogDate == nil {
                lastScannedLogDate = Date()
            }

            let filtered = if let cleared = clearedBeforeDate {
                parsed.filter { $0.date > cleared }
            } else {
                parsed
            }

            self.rawItems = filtered
            await self.applyFilters()
            self.isLoading = false
        } catch {
            guard !Task.isCancelled else { return }
            self.isLoading = false
            self.errorMessage = error.localizedDescription
            Logfile.app.error(
                "[ActivityStore] Failed to fetch activities: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    func fetchLatest() async {
        guard !isLoading else { return }
        let since = lastScannedLogDate ?? rawItems.last?.date ?? clearedBeforeDate ?? selectedTimeRange.since

        do {
            let newActivities = try await queryActivities(since: since, strictlyAfter: true)
            guard !Task.isCancelled, !newActivities.isEmpty else { return }

            self.rawItems.append(contentsOf: newActivities)
            if self.rawItems.count > Self.maxItems {
                self.rawItems.removeFirst(self.rawItems.count - Self.maxItems)
            }
            await self.applyFilters()
        } catch {
            guard !Task.isCancelled else { return }
            Logfile.app.error("[ActivityStore] Polling failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func applyFilters() async {
        guard !Task.isCancelled else { return }
        filterGeneration &+= 1
        let generation = filterGeneration
        let snapshot = rawItems
        let search = searchText
        let timeCutoff = selectedTimeRange.since

        let worker = Task.detached(priority: .userInitiated) { () -> [SecurityActivityItem] in
            let filtered = snapshot.filter { item in
                if Task.isCancelled { return false }
                guard item.date >= timeCutoff else { return false }
                if search.isEmpty { return true }
                return item.targetAppName.localizedCaseInsensitiveContains(search)
                    || (item.senderName?.localizedCaseInsensitiveContains(search) ?? false)
                    || (item.targetAppPath?.localizedCaseInsensitiveContains(search) ?? false)
            }
            let sorted = filtered.sorted { $0.date > $1.date }
            return Self.groupActivities(sorted)
        }
        let results = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }

        guard generation == filterGeneration, !Task.isCancelled else { return }
        self.items = results
    }
}
