//
//  AboutWindowController.swift
//  AppLocker
//
//  Created by Doe Phương on 2/5/26.
//

import AppKit
import SwiftUI

@MainActor
final class AboutWindowController: NSWindowController {
    static let shared = AboutWindowController()

    private init() {
        let hostingController = NSHostingController(rootView: AboutView())
        hostingController.sceneBridgingOptions = []
        hostingController.sizingOptions = [.minSize, .maxSize, .intrinsicContentSize]

        let config = WindowConfiguration(
            sizing: .fixed(WindowLayout.aboutSize)
        )

        let window = WindowManager.createWindow(contentViewController: hostingController, configuration: config)
        super.init(window: window)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static func show() {
        guard let window = shared.window else { return }
        window.setContentSize(WindowLayout.aboutSize)
        window.center()
        shared.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        window.makeFirstResponder(nil)
    }
}
