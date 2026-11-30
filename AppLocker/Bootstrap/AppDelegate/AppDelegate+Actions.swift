//
//  AppDelegate+Actions.swift
//  AppLocker
//
//  Created by Doe Phương on 28/12/25.
//

import AppKit
import Foundation
import ServiceManagement

@MainActor
extension AppDelegate {
    @objc func openAppList() {
        guard ExtensionInstaller.shared.isInstalled else {
            NSApp.activate()
            let result = AlertShow.show(
                title: String(localized: "System Extension Required"),
                message: String(
                    localized: """
                    AppLocker requires its Endpoint Security extension to be enabled in \
                    System Settings to manage applications.
                    """
                ),
                style: .warning,
                buttons: [
                    String(localized: "Open System Settings"),
                    String(localized: "Cancel")
                ],
                cancelIndex: 1,
                defaultIndex: 0
            )
            if case .button(let index, _) = result, index == 0 {
                openSystemSettingsForExtension()
            }
            return
        }

        Task { @MainActor in
            do {
                let success = try await AuthenticationManager.authenticate(
                    reason: String(localized: "authenticate to open the application list")
                )
                if success {
                    AppListWindowController.show()
                    Logfile.app.debug("[Actions] Opened AppList")
                }
            } catch {
                Logfile.app.error(
                    "[Actions] Error opening list app: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    @objc func openSystemSettingsForExtension() {
        let directURLString = "x-apple.systempreferences:com.apple.ExtensionsPreferences"
            + "?extensionPointIdentifier=com.apple.system_extension.endpoint_security.extension-point"

        guard let targetURL = URL(string: directURLString) else {
            SMAppService.openSystemSettingsLoginItems()
            return
        }

        Task { @MainActor in
            if !ExtensionInstaller.shared.isInstalled {
                Logfile.app.notice(
                    "[Actions] ES extension not installed/active. Activating and delaying System Settings open."
                )
                ExtensionInstaller.shared.install()
                try? await Task.sleep(for: .seconds(1.5))
            }

            let isRunning = NSRunningApplication
                .runningApplications(withBundleIdentifier: "com.apple.systempreferences")
                .contains { !$0.isTerminated }

            NSWorkspace.shared.open(targetURL)

            if !isRunning {
                // Cold start: Re-trigger URL after ExtensionKit initializes its view hierarchy
                try? await Task.sleep(for: .milliseconds(1200))
                NSWorkspace.shared.open(targetURL)
            }
        }
    }

    @objc func resumeProtection() {
        guard LockES.shared.isProtectionDisabled else { return }
        LockES.shared.setProtectionDisabled(false)
        Logfile.app.notice("[Actions] Protection resumed by user")
    }

    @objc func openSettings() {
        NSApp.activate()
        SettingsWindowController.show()
    }

    @objc func uninstall() {
        Logfile.app.debug("[Actions] Uninstall Clicked")
        NSApp.activate()

        let uninstallConfirmation = AlertShow.show(
            title: String(localized: "Uninstall AppLocker"),
            message: String(localized: """
                You are about to uninstall AppLocker. This action will delete application locking preferences \
                for all users on this Mac.

                Do you want to continue?
                """),
            style: .critical,
            buttons: [String(localized: "Uninstall"), String(localized: "Cancel")],
            cancelIndex: 1,
            destructiveIndex: 0
        )

        if case .button(index: 0, _) = uninstallConfirmation {
            performUninstall()
        }
    }

    @objc func resetApp() {
        Logfile.app.debug("[Actions] Reset App Clicked")
        NSApp.activate()
        let resetConfirmation = AlertShow.show(
            title: String(localized: "Reset AppLocker"),
            message: String(localized: """
                This operation will delete all settings including the list of locked applications. \
                After successful reset, the application will be reopened.

                Do you want to continue?
                """),
            style: .critical,
            buttons: [String(localized: "Reset"), String(localized: "Cancel")],
            cancelIndex: 1,
            destructiveIndex: 0
        )

        guard case .button(index: 0, _) = resetConfirmation else { return }

        Task { @MainActor [weak self] in
            do {
                let success = try await AuthenticationManager.authenticate(
                    reason: String(localized: "authenticate to reset AppLocker")
                )
                if success {
                    self?.performReset()
                }
            } catch {
                Logfile.app.error(
                    "[Actions] Authentication failed for reset: \(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }

    @objc func checkForUpdates() {
        AppUpdater.shared.checkForUpdates()
        NSApp.activate()
    }

    @objc func showAboutWindow() {
        AboutWindowController.show()
    }

    // MARK: - Helper Methods

    private func performUninstall() {
        Task { [weak self] in
            let uninstallResult = await withCheckedContinuation { continuation in
                ExtensionInstaller.shared.uninstall { result in
                    continuation.resume(returning: result)
                }
            }
            guard let self else { return }

            switch uninstallResult {
            case .success(.completed):
                ESXPCClient.shared.disconnect()

                self.manageAgent(action: .uninstall)
                let configRemoved = self.removeConfig(purgeAll: true)
                let appRemoved = await self.selfRemoveApp()

                if configRemoved && appRemoved {
                    NSApp.terminate(nil)
                } else {
                    AlertShow.showInfo(
                        title: String(localized: "Uninstallation Incomplete"),
                        message: String(
                            localized: "Could not completely remove application files or configuration."
                        ),
                        style: .warning
                    )
                }
            case .success(.requiresReboot):
                Logfile.app.notice("[Actions] System extension deactivation requires reboot before cleanup.")
                AlertShow.showInfo(
                    title: String(localized: "Restart Required"),
                    message: String(
                        localized: """
                        macOS requires a restart to finish removing the AppLocker System Extension. \
                        Please restart your Mac and then run Uninstall again or move AppLocker to the Trash.
                        """
                    ),
                    style: .informational
                )
            case .failure(let error):
                Logfile.app.error(
                    "[Actions] Failed to deactivate system extension: \(error.localizedDescription)"
                )
                AlertShow.showInfo(
                    title: String(localized: "System Extension Uninstallation Failed"),
                    message: error.localizedDescription,
                    style: .critical
                )
            }
        }
    }

    private func performReset() {
        _ = removeConfig(purgeAll: false)
        restartApp()
    }
}
