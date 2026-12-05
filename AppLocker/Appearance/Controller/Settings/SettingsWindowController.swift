//
//  SettingsWindowController.swift
//  AppLocker
//
//  Created by Doe Phương on 26/8/25.
//

import SwiftUI
import AppKit

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private let navigator = SettingsNavigator()
    private let hostingController: NSHostingController<SettingsView>

    private init() {
        let hostingController = NSHostingController(rootView: SettingsView(navigator: navigator))
        hostingController.sceneBridgingOptions = [.toolbars, .title]
        hostingController.sizingOptions = []
        let initialSize = navigator.selectedTab.preferredSize
        hostingController.view.setFrameSize(initialSize)
        self.hostingController = hostingController

        let config = WindowConfiguration(
            sizing: .resizable(initial: initialSize, min: WindowLayout.settingsMinSize),
            surface: .opaque,
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            titleVisibility: .visible,
            titlebarAppearsTransparent: false,
            autosaveName: "SettingsWindow"
        )

        let window = WindowManager.createWindow(contentView: hostingController.view, configuration: config)

        super.init(window: window)
        window.delegate = self

        navigator.onTabChanged = { [weak self] newTab, oldTab in
            guard newTab.preferredSize != oldTab.preferredSize else { return }
            DispatchQueue.main.async {
                self?.resizeWindow(for: newTab)
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static func show() {
        guard let window = shared.window else { return }
        let wasAccessory = NSApp.activationPolicy() != .regular
        WindowManager.activateRegularPolicy(for: window)
        NSApp.activate()
        shared.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        if wasAccessory {
            // shortcut: 50ms lets WindowServer/Dock finish .accessory -> .regular before re-asserting menu bar focus.
            Task { @MainActor [weak window] in
                try? await Task.sleep(for: .milliseconds(50))
                guard let window, window.isVisible, !NSApp.isActive || !window.isKeyWindow else { return }
                NSApp.activate()
                window.makeKeyAndOrderFront(nil)
            }
        }
        NotificationCenter.default.post(name: .settingsWindowDidOpen, object: window)
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.post(name: .settingsWindowWillClose, object: window)
    }

    static func restoreFocusAfterAuthentication() {
        guard let window = shared.window, window.isVisible else { return }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        // shortcut: 80ms delay covers async coreautha dismissal; replace if Apple adds a completion hook.
        Task { @MainActor [weak window] in
            try? await Task.sleep(for: .milliseconds(80))
            guard let window, window.isVisible, !NSApp.isActive || !window.isKeyWindow else { return }
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        var constrained = frameSize
        if constrained.width < WindowLayout.settingsMinSize.width {
            constrained.width = WindowLayout.settingsMinSize.width
        }
        if constrained.height < WindowLayout.settingsMinSize.height {
            constrained.height = WindowLayout.settingsMinSize.height
        }
        return constrained
    }

    func resizeWindow(for tab: SettingsTab) {
        guard let window else { return }

        let targetContentSize = tab.preferredSize
        let extra = extraFrameInsets(for: window)
        let targetFrameWidth = targetContentSize.width + extra.width
        let targetFrameHeight = targetContentSize.height + extra.height
        let targetFrameSize = NSSize(width: targetFrameWidth, height: targetFrameHeight)

        let currentFrame = window.frame
        let widthChanged = abs(currentFrame.width - targetFrameSize.width) > 1
        let heightChanged = abs(currentFrame.height - targetFrameSize.height) > 1
        guard widthChanged || heightChanged else { return }

        let currentTop = currentFrame.origin.y + currentFrame.size.height
        let newOriginY = currentTop - targetFrameSize.height
        let newFrame = NSRect(
            x: currentFrame.origin.x,
            y: newOriginY,
            width: targetFrameSize.width,
            height: targetFrameSize.height
        )

        let screenFrame = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        let finalFrame = constrained(frame: newFrame, targetSize: targetFrameSize, within: screenFrame)
        if window.isVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().setFrame(finalFrame, display: true)
            }
        } else {
            window.setFrame(finalFrame, display: true, animate: false)
        }
    }

    private func extraFrameInsets(for window: NSWindow) -> (width: CGFloat, height: CGFloat) {
        if window.contentLayoutRect.width > 0 && window.contentLayoutRect.height > 0 {
            let extraW = max(0, window.frame.width - window.contentLayoutRect.width)
            let extraH = max(0, window.frame.height - window.contentLayoutRect.height)
            return (extraW, extraH)
        }
        let insets = window.contentView?.safeAreaInsets ?? NSEdgeInsets()
        return (insets.left + insets.right, insets.top + insets.bottom)
    }

    private func constrained(frame: NSRect, targetSize: NSSize, within screenFrame: NSRect?) -> NSRect {
        guard let screenFrame else { return frame }
        var adjusted = frame
        if adjusted.minY < screenFrame.minY {
            adjusted.origin.y = screenFrame.minY
        }
        if adjusted.maxY > screenFrame.maxY {
            adjusted.origin.y = screenFrame.maxY - targetSize.height
        }
        if adjusted.maxX > screenFrame.maxX {
            adjusted.origin.x = screenFrame.maxX - targetSize.width
        }
        if adjusted.minX < screenFrame.minX {
            adjusted.origin.x = screenFrame.minX
        }
        return adjusted
    }
}

extension Notification.Name {
    static let settingsWindowWillClose = Notification.Name("settingsWindowWillClose")
    static let settingsWindowDidOpen = Notification.Name("settingsWindowDidOpen")
}
