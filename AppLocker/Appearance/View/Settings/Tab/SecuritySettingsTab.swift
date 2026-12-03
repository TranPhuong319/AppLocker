//
//  SecuritySettingsTab.swift
//  AppLocker
//
//  Created by Doe Phương on 18/8/25.
//

import SwiftUI

struct SecuritySettingsTab: View {
    @Binding var isUnlocked: Bool
    let isMock: Bool

    private var installer = ExtensionInstaller.shared
    @State private var isProtectionEnabled: Bool = !LockES.shared.isProtectionDisabled
    @State private var allowIncomingCalls: Bool = false
    @State private var autoLockTimeoutMinutes: Int = 0
    @State private var isAuthenticating: Bool = false
    @State private var isConfirmingDisable: Bool = false
    @AppStorage("batchAuthCountdownSeconds") private var authCountdownSeconds: Double = 30

    init(isUnlocked: Binding<Bool> = .constant(false), isMock: Bool = false) {
        self._isUnlocked = isUnlocked
        #if DEBUG
        self.isMock = isMock || PreviewEnvironment.isRunningInPreview
        #else
        self.isMock = isMock
        #endif
    }

    var body: some View {
        Group {
            if isUnlocked || isMock {
                unlockedContent
            } else {
                lockedStateView
            }
        }
        .task {
            syncProtectionStatus()
        }
        .onDisappear {
            if !isMock {
                isUnlocked = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if !isMock {
                isUnlocked = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willBecomeActiveNotification)) { _ in
            syncProtectionStatus()
            if !isMock && !installer.isInstalled {
                installer.refreshStatus()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .protectionStatusDidChange)) { _ in
            syncProtectionStatus()
        }
    }

    private var lockedStateView: some View {
        ContentUnavailableView {
            Label {
                Text("Security Settings Locked")
            } icon: {
                Image(systemName: "lock.fill")
                    .contentTransition(.symbolEffect(.replace.downUp.byLayer))
            }
        } description: {
            Text("Unlock to view security settings")
        } actions: {
            Button(action: unlockSecurityTab) {
                Text("Unlock")
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.windowBackground)
    }

    private var unlockedContent: some View {
        Form {
            Section(header: Text("Application Lock Protection")) {
                Toggle(isOn: Binding(
                    get: { isProtectionEnabled && !isConfirmingDisable && (isMock || installer.isInstalled) },
                    set: { newValue in
                        handleLockToggle(newValue: newValue)
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Application Lock")
                        if isMock || installer.isInstalled {
                            Text(isProtectionEnabled ? "Application Lock is enabled"
                                 : "Application Lock is disabled")
                                .font(.caption)
                                .foregroundStyle(isProtectionEnabled ? .green : .red)
                        }
                    }
                }
                .disabled(!isMock && !installer.isInstalled)
                .allowsHitTesting(!isConfirmingDisable)

                if !isMock && !installer.isInstalled {
                    HStack {
                        Text("System Extension is disabled. Please enable it in System Settings.")
                            .font(.caption)
                            .foregroundStyle(.red)
                        Spacer()
                        Button(action: {
                            NSApp.appDelegate?.openSystemSettingsForExtension()
                        }, label: {
                            Text("Enable Extension")
                        })
                        .controlSize(.small)
                    }
                }

                protectionDescriptionText
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(header: Text("Authentication Popup Timeout")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Popup Countdown")
                        Spacer()
                        Text("\(Int(authCountdownSeconds)) seconds")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .contentTransition(.numericText(value: authCountdownSeconds))
                            .animation(.snappy(duration: 0.2), value: authCountdownSeconds)
                    }
                    Slider(value: $authCountdownSeconds, in: 10...60, step: 5)
                        .labelsHidden()
                    Text("Duration before authentication prompt automatically cancels and aborts app launch.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section(header: Text("Auto-Lock Duration")) {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Lock Session Timeout", selection: Binding(
                        get: { autoLockTimeoutMinutes },
                        set: { newValue in
                            handleAutoLockTimeoutChange(newValue: newValue)
                        }
                    )) {
                        Text("Immediately").tag(0)
                        Text("After 5 minutes").tag(5)
                        Text("After 15 minutes").tag(15)
                        Text("When System Sleeps").tag(-1)
                    }

                    Text("Duration an app stays unlocked after authentication before requiring password again.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section(header: Text("Incoming Calls")) {
                Toggle(isOn: Binding(
                    get: { allowIncomingCalls },
                    set: { newValue in
                        handleIncomingCallsToggle(newValue: newValue)
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Allow Incoming Calls while Locked")
                        Text("Automatically allow FaceTime and Phone to receive incoming calls without password.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear {
            isConfirmingDisable = false
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if !isMock {
                    Button(action: lockSecurityTab) {
                        Label("Lock", systemImage: "lock.open.fill")
                    }
                    .help("Lock security settings")
                }
            }
        }
    }

    @ViewBuilder
    private var protectionDescriptionText: some View {
        if !isMock && !installer.isInstalled {
            Text("Temporarily pause or activate protection for all applications in your lock list.")
        } else if isProtectionEnabled {
            Text("All applications in your lock list require authentication to open.")
        } else {
            Text("Applications in your lock list can temporarily open without authentication.")
        }
    }
}

// MARK: - Actions & State Sync

private extension SecuritySettingsTab {
    func syncProtectionStatus() {
        guard !isMock else { return }
        isProtectionEnabled = !LockES.shared.isProtectionDisabled
        allowIncomingCalls = LockES.shared.allowIncomingCalls
        autoLockTimeoutMinutes = LockES.shared.autoLockTimeoutMinutes
    }

    func unlockSecurityTab() {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        Task {
            defer { isAuthenticating = false }
            do {
                let success = try await AuthenticationManager.authenticate(
                    reason: String(localized: "unlock security settings")
                )
                if success {
                    withAnimation(.snappy(duration: 0.3)) {
                        self.isUnlocked = true
                    }
                }
            } catch {
                Logfile.app.debug(
                    "[SecurityTab] Authentication failed: \(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }

    func lockSecurityTab() {
        withAnimation(.snappy(duration: 0.3)) {
            isUnlocked = false
        }
    }

    func handleLockToggle(newValue: Bool) {
        guard !isConfirmingDisable else { return }

        if !isMock && !newValue {
            isConfirmingDisable = true
            Task { @MainActor in
                let confirmation = AlertShow.show(
                    title: String(localized: "Turn Off Application Lock?"),
                    message: String(localized: """
                        Disabling protection will allow all locked applications to be opened without authentication.

                        Are you sure you want to turn off protection?
                        """),
                    style: .critical,
                    buttons: [String(localized: "Turn Off"), String(localized: "Cancel")],
                    cancelIndex: 1,
                    destructiveIndex: 0
                )

                isConfirmingDisable = false

                guard case .button(index: 0, _) = confirmation else {
                    Logfile.app.info("[SecuritySettings] User cancelled turning off application lock")
                    return
                }

                isProtectionEnabled = false
                LockES.shared.setProtectionDisabled(true)
            }
            return
        }

        isProtectionEnabled = newValue
        guard !isMock else { return }
        LockES.shared.setProtectionDisabled(!newValue)
    }

    func handleAutoLockTimeoutChange(newValue: Int) {
        autoLockTimeoutMinutes = newValue
        guard !isMock else { return }
        LockES.shared.setAutoLockTimeoutMinutes(newValue)
    }

    func handleIncomingCallsToggle(newValue: Bool) {
        allowIncomingCalls = newValue
        guard !isMock else { return }
        LockES.shared.setAllowIncomingCalls(newValue)
    }
}

#Preview {
    SecuritySettingsTab(isMock: true)
}
