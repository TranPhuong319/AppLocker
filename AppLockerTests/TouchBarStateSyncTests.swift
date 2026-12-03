//
//  TouchBarStateSyncTests.swift
//  AppLockerTests
//
//  Created by Doe Phương on 1/12/26.
//

import AppKit
import Foundation
import Testing

@Suite("TouchBar Lock Button & Empty Selection Guard Tests")
@MainActor
struct TouchBarStateSyncTests {
    private func makeIsolatedAppState() throws -> (state: AppState, cleanup: () -> Void) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppLockerTouchBarTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let suiteName = "com.TranPhuong319.TouchBarTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let configStore = ConfigStore(baseDirectoryURL: tempDir, userDefaults: defaults, uid: 501)
        let manager = LockES(configStore: configStore)
        let state = AppState(manager: manager, isMock: true, installedAppsProvider: { [] })

        return (state, {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        })
    }

    @Test("TouchBar Lock button enables and disables synchronously across rapid selection toggles")
    func addAppLockTouchBarButtonUpdatesSynchronouslyOnRapidToggles() throws {
        let env = try makeIsolatedAppState()
        defer { env.cleanup() }

        let touchBarManager = TouchBarManager(appState: env.state)
        let touchBar = touchBarManager.makeTouchBar(for: .addAppPopup)
        let groupItem = try #require(
            touchBar.item(forIdentifier: .addAppButtons) as? NSGroupTouchBarItem
        )
        let lockItem = try #require(
            groupItem.groupTouchBar.item(
                forIdentifier: NSTouchBarItem.Identifier("com.TranPhuong319.AppLocker.addAppLock")
            ) as? NSButtonTouchBarItem
        )

        #expect(lockItem.isEnabled == false)
        #expect((lockItem.view as? NSButton)?.isEnabled == false)

        env.state.selectedToLock.insert("/Applications/A.app")
        #expect(lockItem.isEnabled == true)
        #expect((lockItem.view as? NSButton)?.isEnabled == true)

        env.state.selectedToLock.insert("/Applications/B.app")
        #expect(lockItem.isEnabled == true)

        env.state.selectedToLock.remove("/Applications/A.app")
        #expect(lockItem.isEnabled == true)

        env.state.selectedToLock.remove("/Applications/B.app")
        #expect(lockItem.isEnabled == false)
        #expect((lockItem.view as? NSButton)?.isEnabled == false)

        env.state.selectedToLock.insert("/Applications/C.app")
        env.state.selectedToLock.removeAll()
        #expect(lockItem.isEnabled == false)
        #expect((lockItem.view as? NSButton)?.isEnabled == false)
    }

    @Test("lockSelectedApps, unlockQueuedApps, and toggleLockPopup ignore empty app sets")
    func emptyLockAndUnlockActionsDoNotShowPopup() throws {
        let env = try makeIsolatedAppState()
        defer { env.cleanup() }

        env.state.showingAddApp = true
        env.state.selectedToLock = []
        env.state.lockSelectedApps()
        #expect(env.state.showingAddApp == true)
        #expect(env.state.showingLockingPopup == false)
        #expect(env.state.lockingMessage.isEmpty)

        env.state.toggleLockPopup(for: [], locking: true)
        #expect(env.state.showingLockingPopup == false)

        env.state.showingDeleteQueue = true
        env.state.deleteQueue = []
        env.state.unlockQueuedApps()
        #expect(env.state.showingDeleteQueue == true)
        #expect(env.state.showingLockingPopup == false)
    }

    @Test("TouchBar search item reads and writes injected AppState rather than shared")
    func searchTouchBarItemUsesInjectedAppState() throws {
        let env = try makeIsolatedAppState()
        defer { env.cleanup() }

        let touchBarManager = TouchBarManager(appState: env.state)
        let touchBar = touchBarManager.makeTouchBar(for: .mainWindow)
        let searchItem = try #require(
            touchBar.item(forIdentifier: .searchItem) as? SearchTouchBarItem
        )

        env.state.searchTextLockApps = "Safari"
        #expect(AppState.shared.searchTextLockApps != "Safari" || env.state === AppState.shared)

        searchItem.showPopover(nil)
        #expect(env.state.isSearchPresented == true)
        searchItem.dismissPopover(nil)
        #expect(env.state.isSearchPresented == false)
    }
}
