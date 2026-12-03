//
//  ActivitySettingsTab.swift
//  AppLocker
//
//  Created by Doe Phương on 27/10/26.
//

import SwiftUI

// MARK: - Activity Settings Tab

struct ActivitySettingsTab: View {
    let isMock: Bool

    @AppStorage("activitySelectedTimeRange") private var storedTimeRange: LogTimeRange = .currentSession
    @State private var activityStore = ActivityStore()
    @State private var refreshTrigger: Int = 0
    @Environment(\.controlActiveState) private var controlActiveState

    private static let sharedRelativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    var dateFormatter: DateFormatter { AppLogEntry.sharedTimestampFormatter }
    var relativeFormatter: RelativeDateTimeFormatter { Self.sharedRelativeFormatter }

    init(isMock: Bool = false) {
        self.isMock = isMock
    }

    var body: some View {
        activityContent
            .searchable(text: $activityStore.searchText, prompt: "Search activity…")
            .toolbar {
                activityToolbarContent
            }
            .task {
                guard !isMock else { return }
                activityStore.startPolling(
                    initiallyPaused: controlActiveState == .inactive,
                    timeRange: storedTimeRange
                )
            }
            .onChange(of: controlActiveState) { _, newValue in
                guard !isMock else { return }
                activityStore.setPollingPaused(newValue == .inactive)
            }
            .onChange(of: activityStore.selectedTimeRange) { _, newValue in
                storedTimeRange = newValue
            }
            .onDisappear {
                activityStore.stopPolling()
            }
            .onReceive(NotificationCenter.default.publisher(for: .settingsWindowWillClose)) { _ in
                activityStore.stopPolling()
            }
            .onReceive(NotificationCenter.default.publisher(for: .settingsWindowDidOpen)) { _ in
                guard !isMock else { return }
                activityStore.startPolling(initiallyPaused: controlActiveState == .inactive)
            }
    }

    // MARK: - Activity Content

    @ViewBuilder
    private var activityContent: some View {
        if activityStore.isLoading && activityStore.items.isEmpty {
            loadingPlaceholder
        } else if let error = activityStore.errorMessage, activityStore.items.isEmpty {
            errorPlaceholder(error)
        } else if activityStore.items.isEmpty {
            emptyPlaceholder
        } else {
            activityList
        }
    }

    private var activityList: some View {
        ScrollView {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                LazyVStack(spacing: 8) {
                    ForEach(activityStore.items) { item in
                        ActivityRowView(
                            item: item,
                            currentDate: context.date,
                            dateFormatter: dateFormatter,
                            relativeFormatter: relativeFormatter
                        )
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: - Placeholders

    private var loadingPlaceholder: some View {
        ContentUnavailableView {
            ProgressView()
                .controlSize(.regular)
                .padding(.bottom, 2)
            Text("Loading activity…")
                .font(.headline)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorPlaceholder(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Could not load activity", systemImage: "exclamationmark.triangle.fill")
        } description: {
            Text(message)
        } actions: {
            Button("Retry") {
                activityStore.startPolling()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyPlaceholder: some View {
        ContentUnavailableView(
            "No Security Activity Found",
            systemImage: "shield.slash",
            description: Text("Security events like app locks, approvals, and tamper attempts will appear here.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var activityToolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Picker("Time Range", selection: $activityStore.selectedTimeRange) {
                ForEach(LogTimeRange.allCases) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.menu)

            refreshButton

            Button(action: {
                activityStore.clearLogs()
            }, label: {
                Label("Clear Activity", systemImage: "trash")
            })
            .help("Clear current activity view")
        }
    }

    @ViewBuilder
    private var refreshButton: some View {
        Button(action: {
            refreshTrigger += 1
            guard !isMock else { return }
            #if DEBUG
            if NSEvent.modifierFlags.contains(.option) {
                activityStore.stopPolling()
                activityStore.items = []
                activityStore.errorMessage = "The operation couldn’t be completed. (OSLogStore error 1 - Access Denied)"
                return
            }
            #endif
            activityStore.reload()
        }, label: {
            Label {
                Text("Refresh")
            } icon: {
                RefreshToolbarIcon(trigger: refreshTrigger)
            }
        })
        .help("Refresh activity")
    }
}

#Preview {
    ActivitySettingsTab(isMock: true)
        .frame(width: 680, height: 460)
}
