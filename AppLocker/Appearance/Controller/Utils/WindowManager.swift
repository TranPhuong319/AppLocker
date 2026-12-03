//
//  WindowManager.swift
//  AppLocker
//
//  Created by Doe Phương on 29/3/26.
//

import AppKit

enum WindowSurface {
    case opaque
    case floatingGlass
}

enum WindowSizing {
    case fixed(NSSize)
    case resizable(initial: NSSize, min: NSSize, max: NSSize? = nil)

    var initialSize: NSSize {
        switch self {
        case .fixed(let size), .resizable(let size, _, _):
            return size
        }
    }

    var minSize: NSSize {
        switch self {
        case .fixed(let size):
            return size
        case .resizable(_, let min, _):
            return min
        }
    }

    var maxSize: NSSize? {
        switch self {
        case .fixed(let size):
            return size
        case .resizable(_, _, let max):
            return max
        }
    }

    var isResizable: Bool {
        if case .resizable = self { return true }
        return false
    }
}

struct WindowConfiguration {
    var title: String?
    var sizing: WindowSizing
    var surface: WindowSurface = .floatingGlass
    var styleMask: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]
    var level: NSWindow.Level = .normal
    var titleVisibility: NSWindow.TitleVisibility = .hidden
    var titlebarAppearsTransparent: Bool = true
    var wantsLayer: Bool = false
    var autosaveName: NSWindow.FrameAutosaveName?

    var effectiveStyleMask: NSWindow.StyleMask {
        var mask = styleMask
        if sizing.isResizable {
            mask.insert(.resizable)
        }
        return mask
    }
}

@MainActor
enum WindowManager {
    private static var regularPolicyWindows = NSHashTable<NSWindow>.weakObjects()
    private static var regularPolicyCloseObservers: [ObjectIdentifier: NSObjectProtocol] = [:]
    private static var hasConfiguredTheme = false
    private static var activeThemeAppearance: NSAppearance?

    static var regularPolicyWindowCount: Int {
        pruneDeallocatedRegularWindows()
        return regularPolicyWindows.allObjects.count
    }

    static func appearance(forTheme theme: String) -> NSAppearance? {
        switch theme {
        case "Light":
            return NSAppearance(named: .aqua)
        case "Dark":
            return NSAppearance(named: .darkAqua)
        default:
            return nil
        }
    }

    static func setThemeAppearance(_ appearance: NSAppearance?) {
        hasConfiguredTheme = true
        activeThemeAppearance = appearance
    }

    static func resolveAppearance(userDefaults: UserDefaults = .standard) -> NSAppearance? {
        if hasConfiguredTheme {
            return activeThemeAppearance
        }
        let theme = userDefaults.string(forKey: "appTheme") ?? "System"
        return appearance(forTheme: theme)
    }

    static func resetForTesting() {
        hasConfiguredTheme = false
        activeThemeAppearance = nil
        for observer in regularPolicyCloseObservers.values {
            NotificationCenter.default.removeObserver(observer)
        }
        regularPolicyCloseObservers.removeAll()
        regularPolicyWindows.removeAllObjects()
    }

    /// Registers a window as requiring `.regular` activation policy (Dock icon & menu bar)
    /// and switches the application policy if needed.
    static func activateRegularPolicy(for window: NSWindow) {
        pruneDeallocatedRegularWindows()
        let key = ObjectIdentifier(window)
        if !regularPolicyWindows.contains(window) {
            regularPolicyWindows.add(window)
        }
        if regularPolicyCloseObservers[key] == nil {
            let observer = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak window] _ in
                MainActor.assumeIsolated {
                    if let window {
                        deactivateRegularPolicy(for: window)
                    } else {
                        pruneDeallocatedRegularWindows()
                        syncActivationPolicy()
                    }
                }
            }
            regularPolicyCloseObservers[key] = observer
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
    }

    /// Unregisters a closing window from `.regular` activation policy and reverts to
    /// `.accessory` once no registered regular windows remain open.
    static func deactivateRegularPolicy(for window: NSWindow) {
        let key = ObjectIdentifier(window)
        regularPolicyWindows.remove(window)
        if let observer = regularPolicyCloseObservers.removeValue(forKey: key) {
            NotificationCenter.default.removeObserver(observer)
        }
        pruneDeallocatedRegularWindows()
        syncActivationPolicy()
    }

    static func createWindow(
        contentView: NSView,
        configuration: WindowConfiguration
    ) -> NSWindow {
        let initialRect = NSRect(origin: .zero, size: configuration.sizing.initialSize)
        let window = NSWindow(
            contentRect: initialRect,
            styleMask: configuration.effectiveStyleMask,
            backing: .buffered,
            defer: false
        )
        window.contentView = contentView
        configure(window: window, configuration: configuration)
        return window
    }

    static func createWindow(
        contentViewController: NSViewController,
        configuration: WindowConfiguration
    ) -> NSWindow {
        let window = NSWindow(contentViewController: contentViewController)
        configure(window: window, configuration: configuration)
        return window
    }

    private static func configure(window: NSWindow, configuration: WindowConfiguration) {
        window.appearance = resolveAppearance()
        window.styleMask = configuration.effectiveStyleMask
        window.backingType = .buffered
        if let title = configuration.title {
            window.title = title
        }
        window.isReleasedWhenClosed = false
        window.level = configuration.level
        window.titleVisibility = configuration.titleVisibility
        window.titlebarAppearsTransparent = configuration.titlebarAppearsTransparent
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = false
        window.collectionBehavior.insert(.fullScreenNone)

        applySurface(configuration.surface, to: window)

        if configuration.wantsLayer {
            window.contentView?.wantsLayer = true
        }

        applySizingAndPositioning(configuration.sizing, autosaveName: configuration.autosaveName, to: window)
    }

    private static func applySurface(_ surface: WindowSurface, to window: NSWindow) {
        switch surface {
        case .opaque:
            window.isOpaque = true
            window.backgroundColor = .windowBackgroundColor
        case .floatingGlass:
            window.isOpaque = false
            window.backgroundColor = .clear
        }
    }

    private static func applySizingAndPositioning(
        _ sizing: WindowSizing,
        autosaveName: NSWindow.FrameAutosaveName?,
        to window: NSWindow
    ) {
        window.minSize = sizing.minSize
        if let maxSize = sizing.maxSize {
            window.maxSize = maxSize
        }

        if let autosaveName {
            // Prioritize restoring an existing frame from UserDefaults; fall back to default size and center
            let didRestoreFrame = window.setFrameUsingName(autosaveName)
            if !didRestoreFrame {
                window.setContentSize(sizing.initialSize)
                window.center()
            }
            _ = window.setFrameAutosaveName(autosaveName)
        } else {
            window.setContentSize(sizing.initialSize)
            window.center()
        }
    }

    private static func pruneDeallocatedRegularWindows() {
        let liveIDs = Set(regularPolicyWindows.allObjects.map(ObjectIdentifier.init))
        let staleKeys = regularPolicyCloseObservers.keys.filter { !liveIDs.contains($0) }
        for key in staleKeys {
            if let observer = regularPolicyCloseObservers.removeValue(forKey: key) {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }

    private static func syncActivationPolicy() {
        if regularPolicyWindows.allObjects.isEmpty && NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
