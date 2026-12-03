//
//  BatchAuthWindowController.swift
//  AppLocker
//
//  Created by Doe Phương on 31/7/26.
//

import AppKit
import Foundation
import SwiftUI
import os

@MainActor
final class BatchAuthWindowController: NSWindowController, NSWindowDelegate {
    static let shared = BatchAuthWindowController()

    var isWindowVisible: Bool {
        window?.isVisible ?? false
    }

    private init() {
        let contentView = BatchAuthView(
            coordinator: AuthCoordinator.shared,
            onAuthenticate: {
                AuthCoordinator.shared.handleAuthenticate()
            },
            onCancel: {
                AuthCoordinator.shared.handleCancel()
            }
        )
        let hostingController = NSHostingController(rootView: contentView)
        hostingController.sceneBridgingOptions = [.toolbars, .title]
        hostingController.view.setFrameSize(WindowLayout.batchAuthSize)

        let config = WindowConfiguration(
            title: String(localized: "Authentication"),
            sizing: .fixed(WindowLayout.batchAuthSize),
            level: .floating,
            titleVisibility: .visible
        )

        let window = WindowManager.createWindow(contentViewController: hostingController, configuration: config)
        let toolbar = NSToolbar(identifier: "BatchAuthToolbar")
        window.toolbar = toolbar
        super.init(window: window)
        window.delegate = self
        AuthCoordinator.shared.configureUIDependencies()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showWindow() {
        guard let window = window else { return }

        if !window.isVisible {
            window.center()
        }

        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func hideWindow() {
        window?.orderOut(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        AuthCoordinator.shared.handleCancel()
        return true
    }
}

extension AuthCoordinator {
    func configureUIDependencies() {
        self.dependencies.isBatchWindowVisible = {
            BatchAuthWindowController.shared.isWindowVisible
        }
        self.dependencies.showBatchWindow = {
            BatchAuthWindowController.shared.showWindow()
        }
        self.dependencies.hideBatchWindow = {
            BatchAuthWindowController.shared.hideWindow()
        }
        self.dependencies.sendBlockedNotification = { appName in
            NSApp.appDelegate?.sendBlockedNotification(appName: appName)
        }
    }
}
