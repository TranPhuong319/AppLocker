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
    @Test("TouchBar Lock button enables and disables synchronously across rapid selection toggles")
    func addAppLockTouchBarButtonUpdatesSynchronouslyOnRapidToggles() throws {
        let env = try IsolatedStateEnv.make(prefix: "TouchBarTests")
        defer { env.cleanup() }
        let state = AppState(manager: env.manager, isMock: true, installedAppsProvider: { [] })

        let touchBarManager = TouchBarManager(appState: state)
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

        state.selectedToLock.insert("/Applications/A.app")
        #expect(lockItem.isEnabled == true)
        #expect((lockItem.view as? NSButton)?.isEnabled == true)

        state.selectedToLock.insert("/Applications/B.app")
        #expect(lockItem.isEnabled == true)

        state.selectedToLock.remove("/Applications/A.app")
        #expect(lockItem.isEnabled == true)

        state.selectedToLock.remove("/Applications/B.app")
        #expect(lockItem.isEnabled == false)
        #expect((lockItem.view as? NSButton)?.isEnabled == false)

        state.selectedToLock.insert("/Applications/C.app")
        state.selectedToLock.removeAll()
        #expect(lockItem.isEnabled == false)
        #expect((lockItem.view as? NSButton)?.isEnabled == false)
    }

    @Test("lockSelectedApps, unlockQueuedApps, and toggleLockPopup ignore empty app sets")
    func emptyLockAndUnlockActionsDoNotShowPopup() throws {
        let env = try IsolatedStateEnv.make(prefix: "TouchBarTests")
        defer { env.cleanup() }
        let state = AppState(manager: env.manager, isMock: true, installedAppsProvider: { [] })

        state.showingAddApp = true
        state.selectedToLock = []
        state.lockSelectedApps()
        #expect(state.showingAddApp == true)
        #expect(state.showingLockingPopup == false)
        #expect(state.lockingMessage.isEmpty)

        state.toggleLockPopup(for: [], locking: true)
        #expect(state.showingLockingPopup == false)

        state.showingDeleteQueue = true
        state.deleteQueue = []
        state.unlockQueuedApps()
        #expect(state.showingDeleteQueue == true)
        #expect(state.showingLockingPopup == false)
    }

    @Test("TouchBar search item reads and writes injected AppState rather than shared")
    func searchTouchBarItemUsesInjectedAppState() throws {
        let env = try IsolatedStateEnv.make(prefix: "TouchBarTests")
        defer { env.cleanup() }
        let state = AppState(manager: env.manager, isMock: true, installedAppsProvider: { [] })

        let touchBarManager = TouchBarManager(appState: state)
        let touchBar = touchBarManager.makeTouchBar(for: .mainWindow)
        let searchItem = try #require(
            touchBar.item(forIdentifier: .searchItem) as? SearchTouchBarItem
        )

        state.searchTextLockApps = "Safari"
        #expect(AppState.shared.searchTextLockApps != "Safari" || state === AppState.shared)

        searchItem.showPopover(nil)
        #expect(state.isSearchPresented == true)
        searchItem.dismissPopover(nil)
        #expect(state.isSearchPresented == false)
    }
}
