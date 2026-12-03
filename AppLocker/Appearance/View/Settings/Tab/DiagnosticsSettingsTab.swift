//
//  DiagnosticsSettingsTab.swift
//  AppLocker
//
//  Created by Doe Phương on 30/9/25.
//

import SwiftUI
import OSLog
import UniformTypeIdentifiers

// MARK: - Diagnostics Settings Tab

struct DiagnosticsSettingsTab: View {
    let isMock: Bool

    @AppStorage("collapseRepeatingLogs") var collapseRepeatingLogs: Bool = true
    @AppStorage("logsSelectedTimeRange") var storedTimeRange: LogTimeRange = .currentSession
    @AppStorage("logsSelectedSubsystem") var storedSubsystem: LogSubsystemFilter = .all
    @AppStorage("logsSelectedLevel") var storedLevel: LogLevelFilter = .all
    @State var logStore = LogStore()
    @State var selectionManager = LogSelectionManager()
    @State var isExporting: Bool = false
    @State var exportDocument = LogTextDocument(text: "")
    @State var isExportSuccess: Bool = false
    @State var resetExportTask: Task<Void, Never>?
    @State var refreshTrigger: Int = 0
    @State var displayLimit: Int = 500
    @State var isAtBottom: Bool = true
    @State var scrollToBottomTrigger: Int = 0
    @FocusState var isSearchFocused: Bool
    @Environment(\.controlActiveState) var controlActiveState

    var dateFormatter: DateFormatter { AppLogEntry.sharedTimestampFormatter }

    var displayEntries: [GroupedLogEntry] {
        if collapseRepeatingLogs {
            return Array(logStore.groupedFilteredEntries.suffix(displayLimit))
        }
        return logStore.filteredEntries.suffix(displayLimit).map { GroupedLogEntry(entry: $0, count: 1) }
    }

    var totalMatchedRowCount: Int {
        collapseRepeatingLogs ? logStore.groupedFilteredEntries.count : logStore.filteredEntries.count
    }

    init(isMock: Bool = false) {
        self.isMock = isMock
    }

    var body: some View {
        diagnosticsListContent
            .searchable(text: $logStore.searchText, prompt: "Search logs…")
            .modifier(LogSearchFocusModifier(isFocused: $isSearchFocused))
            .toolbar {
                diagnosticsToolbarContent
            }
            .task {
                guard !isMock else { return }
                logStore.startPolling(
                    initiallyPaused: controlActiveState == .inactive,
                    timeRange: storedTimeRange,
                    subsystem: storedSubsystem,
                    level: storedLevel
                )
            }
            .onChange(of: controlActiveState) { _, newValue in
                guard !isMock else { return }
                logStore.setPollingPaused(newValue == .inactive)
            }
            .onChange(of: logStore.selectedTimeRange) { _, newValue in
                storedTimeRange = newValue
                displayLimit = 500
            }
            .onChange(of: logStore.selectedSubsystem) { _, newValue in
                storedSubsystem = newValue
                displayLimit = 500
            }
            .onChange(of: logStore.selectedLevel) { _, newValue in
                storedLevel = newValue
                displayLimit = 500
            }
            .onDisappear { logStore.stopPolling() }
            .onReceive(NotificationCenter.default.publisher(for: .settingsWindowWillClose)) { _ in
                logStore.stopPolling()
            }
            .onReceive(NotificationCenter.default.publisher(for: .settingsWindowDidOpen)) { _ in
                guard !isMock else { return }
                logStore.startPolling(initiallyPaused: controlActiveState == .inactive)
            }
            .fileExporter(
                isPresented: $isExporting,
                document: exportDocument,
                contentType: LogTextDocument.logContentType,
                defaultFilename: exportFilename
            ) { result in
                if case .success = result {
                    handleExportSuccess()
                }
            }
    }

    // MARK: - Diagnostics Content

    @ViewBuilder
    private var diagnosticsListContent: some View {
        if logStore.isLoading && logStore.filteredEntries.isEmpty {
            loadingPlaceholder
        } else if let error = logStore.errorMessage, logStore.filteredEntries.isEmpty {
            errorPlaceholder(error)
        } else if logStore.filteredEntries.isEmpty {
            emptyPlaceholder
        } else {
            diagnosticsTableView
        }
    }
}

// MARK: - Row Copy Button

struct LogRowCopyButton: View {
    let entry: AppLogEntry
    let dateFormatter: DateFormatter
    @State private var isCopied: Bool = false
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
        Button(action: copyEntry) {
            copyIcon
        }
        .buttonStyle(.plain)
        .help("Copy entry")
        .accessibilityLabel("Copy log entry")
    }

    private var copyIcon: some View {
        Image(systemName: isCopied ? "checkmark.circle.fill" : "doc.on.doc")
            .magicSymbolReplace()
            .font(.caption)
            .foregroundStyle(isCopied ? Color.green : Color.secondary)
    }

    private func copyEntry() {
        NSPasteboard.general.copyText(entry.formatted(dateFormatter: dateFormatter))
        withAnimation {
            isCopied = true
        }
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(1.5))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            withAnimation {
                isCopied = false
            }
        }
    }
}

#Preview {
    DiagnosticsSettingsTab(isMock: true)
        .frame(
            width: WindowLayout.settingsDiagnosticsSize.width,
            height: WindowLayout.settingsDiagnosticsSize.height
        )
}
