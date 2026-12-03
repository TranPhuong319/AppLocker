//
//  WindowManagerTests.swift
//  AppLockerTests
//
//  Created by Doe Phương on 2/12/26.
//

import AppKit
import Foundation
import Testing

@MainActor
@Suite(.serialized)
struct WindowManagerTests {
    private func resetState(restoring policy: NSApplication.ActivationPolicy) {
        WindowManager.resetForTesting()
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
        }
    }

    @Test func opaqueSurfaceAndInvariantsAppliedForContentView() {
        _ = NSApplication.shared
        let previousPolicy = NSApp.activationPolicy()
        defer { resetState(restoring: previousPolicy) }

        let contentView = NSView(frame: .zero)
        let config = WindowConfiguration(
            title: "Settings",
            sizing: .resizable(
                initial: NSSize(width: 720, height: 500),
                min: NSSize(width: 680, height: 460)
            ),
            surface: .opaque,
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            titleVisibility: .visible,
            titlebarAppearsTransparent: false
        )

        let window = WindowManager.createWindow(contentView: contentView, configuration: config)

        #expect(window.contentView === contentView)
        #expect(window.title == "Settings")
        #expect(window.isOpaque)
        #expect(window.backgroundColor == .windowBackgroundColor)
        #expect(window.styleMask.contains(.resizable))
        #expect(window.titlebarSeparatorStyle == .none)
        #expect(!window.isReleasedWhenClosed)
        #expect(!window.isMovableByWindowBackground)
        #expect(window.collectionBehavior.contains(.fullScreenNone))
        #expect(window.minSize == NSSize(width: 680, height: 460))
        #expect(window.contentLayoutRect.size.width >= 680)
    }

    @Test func floatingGlassFixedSizingAndLayerForViewController() {
        _ = NSApplication.shared
        let previousPolicy = NSApp.activationPolicy()
        defer { resetState(restoring: previousPolicy) }

        let controller = NSViewController()
        controller.view = NSView(frame: .zero)
        let fixedSize = NSSize(width: 440, height: 360)
        let config = WindowConfiguration(
            sizing: .fixed(fixedSize),
            wantsLayer: true
        )

        let window = WindowManager.createWindow(contentViewController: controller, configuration: config)

        #expect(window.contentViewController === controller)
        #expect(!window.isOpaque)
        #expect(window.backgroundColor == .clear)
        #expect(!window.styleMask.contains(.resizable))
        #expect(window.minSize == fixedSize)
        #expect(window.maxSize == fixedSize)
        #expect(window.contentView?.wantsLayer == true)
        #expect(window.contentRect(forFrameRect: window.frame).size == fixedSize)
    }

    @Test func autosaveRestoresValidFrameAndFallsBackWhenCorrupted() {
        _ = NSApplication.shared
        let previousPolicy = NSApp.activationPolicy()
        let autosaveName = "WindowManagerTests_\(UUID().uuidString)"
        let defaultsKey = "NSWindow Frame \(autosaveName)"
        defer {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
            resetState(restoring: previousPolicy)
        }

        let initialSize = NSSize(width: 680, height: 460)
        let savedContentSize = NSSize(width: 780, height: 540)
        let config = WindowConfiguration(
            sizing: .resizable(initial: initialSize, min: initialSize),
            surface: .opaque,
            autosaveName: autosaveName
        )

        let seedWindow = WindowManager.createWindow(contentView: NSView(), configuration: config)
        seedWindow.setContentSize(savedContentSize)
        seedWindow.saveFrame(usingName: autosaveName)

        let restoredWindow = WindowManager.createWindow(contentView: NSView(), configuration: config)
        let restoredContentSize = restoredWindow.contentRect(forFrameRect: restoredWindow.frame).size
        #expect(abs(restoredContentSize.width - savedContentSize.width) < 1)
        #expect(abs(restoredContentSize.height - savedContentSize.height) < 1)

        UserDefaults.standard.set("corrupted-frame-value", forKey: defaultsKey)
        let fallbackWindow = WindowManager.createWindow(contentView: NSView(), configuration: config)
        let fallbackContentSize = fallbackWindow.contentRect(forFrameRect: fallbackWindow.frame).size
        #expect(abs(fallbackContentSize.width - initialSize.width) < 1)
        #expect(abs(fallbackContentSize.height - initialSize.height) < 1)
    }

    @Test func themeAppearanceResolutionAvoidsRedundantSystemFallback() {
        let suiteName = "WindowManagerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let previousPolicy = NSApp.activationPolicy()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            resetState(restoring: previousPolicy)
        }

        WindowManager.resetForTesting()
        defaults.set("Dark", forKey: "appTheme")
        #expect(WindowManager.resolveAppearance(userDefaults: defaults)?.name == .darkAqua)

        defaults.set("Light", forKey: "appTheme")
        #expect(WindowManager.resolveAppearance(userDefaults: defaults)?.name == .aqua)

        // Once AppDelegate configures System (nil), resolveAppearance must not fall back to UserDefaults
        WindowManager.setThemeAppearance(nil)
        #expect(WindowManager.resolveAppearance(userDefaults: defaults) == nil)
    }

    @Test func regularPolicyRevertsOnCloseAndDoesNotLeakDeallocatedWindows() {
        _ = NSApplication.shared
        let previousPolicy = NSApp.activationPolicy()
        defer { resetState(restoring: previousPolicy) }

        let config = WindowConfiguration(sizing: .fixed(NSSize(width: 300, height: 200)))
        let window = WindowManager.createWindow(contentView: NSView(), configuration: config)

        WindowManager.activateRegularPolicy(for: window)
        #expect(WindowManager.regularPolicyWindowCount == 1)

        // Closing without manual deactivateRegularPolicy should still clean up via willCloseNotification
        window.close()
        #expect(WindowManager.regularPolicyWindowCount == 0)

        autoreleasepool {
            let ephemeralWindow = WindowManager.createWindow(contentView: NSView(), configuration: config)
            WindowManager.activateRegularPolicy(for: ephemeralWindow)
            #expect(WindowManager.regularPolicyWindowCount == 1)
        }
        #expect(WindowManager.regularPolicyWindowCount == 0)
    }
}
