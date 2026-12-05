//
//  AppIconProviderTests.swift
//  AppLockerTests
//
//  Created by Doe Phương on 4/12/26.
//

import AppKit
import Darwin
import Foundation
import Testing

@Suite("AppIconProvider Rasterization, Performance & Memory Tests", .serialized)
struct AppIconProviderTests {

    @Test("AppIconProvider load time performance: cold vs cached retrieval")
    @MainActor
    func iconLoadTimePerformanceAndCaching() async {
        let provider = AppIconProvider.shared
        let testPath = "/System/Applications/Calculator.app"
        provider.invalidateIcon(for: testPath)

        let clock = ContinuousClock()

        let coldStart = clock.now
        _ = await provider.loadIcon(for: testPath, size: 32)
        let coldDuration = clock.now - coldStart

        let cachedStart = clock.now
        _ = await provider.loadIcon(for: testPath, size: 32)
        let cachedDuration = clock.now - cachedStart

        #expect(provider.cachedIcon(for: testPath, size: 32) != nil)
        #expect(cachedDuration < coldDuration)
        #expect(cachedDuration < .milliseconds(2))
    }

    @Test("AppIconProvider invalidation and cache eviction releases image references")
    @MainActor
    func iconInvalidationAndEviction() async {
        let provider = AppIconProvider.shared
        let testPath = "/System/Applications/TextEdit.app"

        _ = await provider.loadIcon(for: testPath, size: 32)
        #expect(provider.cachedIcon(for: testPath, size: 32) != nil)

        provider.invalidateIcon(for: testPath)
        #expect(provider.cachedIcon(for: testPath, size: 32) == nil)
    }

    @Test("AppIconProvider drawing handler produces exact target dimension and draws cleanly")
    @MainActor
    func iconDrawingHandlerCorrectness() async {
        let provider = AppIconProvider.shared
        let icon = await provider.loadIcon(for: "/System/Applications/Utilities/Terminal.app", size: 48)

        #expect(icon.size.width == 48)
        #expect(icon.size.height == 48)

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 48,
            pixelsHigh: 48,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        #expect(rep != nil)
        if let rep {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            icon.draw(in: NSRect(x: 0, y: 0, width: 48, height: 48))
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    @Test("AppIconProvider memory footprint remains bounded under repetitive loads")
    @MainActor
    func idleMemoryStabilityUnderLoad() async {
        let provider = AppIconProvider.shared
        let testApps = [
            "/System/Applications/Calculator.app",
            "/System/Applications/TextEdit.app",
            "/System/Applications/Utilities/Terminal.app",
            "/Applications/Safari.app"
        ]

        func residentMemoryBytes() -> UInt64 {
            var taskInfo = mach_task_basic_info()
            var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / 4)
            let result = withUnsafeMutablePointer(to: &taskInfo) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: 1) { intPtr in
                    task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
                }
            }
            return result == KERN_SUCCESS ? taskInfo.resident_size : 0
        }

        let baselineMemory = residentMemoryBytes()

        for _ in 0..<10 {
            for app in testApps {
                for size in [16, 24, 32, 48, 64] as [CGFloat] {
                    _ = await provider.loadIcon(for: app, size: size)
                }
            }
        }

        for app in testApps {
            provider.invalidateIcon(for: app)
        }

        try? await Task.sleep(for: .milliseconds(50))

        let settledMemory = residentMemoryBytes()
        if baselineMemory > 0 && settledMemory > baselineMemory {
            let growthMB = Double(settledMemory - baselineMemory) / (1024.0 * 1024.0)
            #expect(growthMB < 25.0)
        }
    }

    @Test("AppIconProvider.loadIcon caches valid app icons asynchronously and handles missing paths")
    @MainActor
    func appIconProviderLoadsAndCachesIconsAsynchronously() async {
        let provider = AppIconProvider.shared
        let calcPath = "/System/Applications/Calculator.app"
        provider.invalidateIcon(for: calcPath)
        #expect(provider.cachedIcon(for: calcPath, size: 32) == nil)

        let loaded = await provider.loadIcon(for: calcPath, size: 32)
        #expect(loaded.size == NSSize(width: 32, height: 32))
        #expect(provider.cachedIcon(for: calcPath, size: 32) != nil)

        let missingPath = "/tmp/NonExistent-\(UUID().uuidString).app"
        let missing = await provider.loadIcon(for: missingPath, size: 32)
        #expect(missing == provider.defaultPlaceholder(size: 32))
        #expect(provider.cachedIcon(for: missingPath, size: 32) == nil)

        let revisionBefore = provider.revision
        provider.invalidateIcon(for: missingPath)
        #expect(provider.revision == revisionBefore &+ 1)
    }

    @Test("AppIconProvider invalidates all cached icons on Tier 2 icon appearance notification")
    @MainActor
    func iconAppearanceNotificationInvalidatesCache() async {
        let provider = AppIconProvider.shared
        let testPath = "/System/Applications/Calculator.app"
        _ = await provider.loadIcon(for: testPath, size: 32)
        #expect(provider.cachedIcon(for: testPath, size: 32) != nil)

        let revisionBefore = provider.revision
        NSWorkspace.shared.notificationCenter.post(
            name: NSNotification.Name("NSWorkspaceIconAppearanceConfigurationDidChangeNotification"),
            object: nil
        )

        #expect(provider.cachedIcon(for: testPath, size: 32) == nil)
        #expect(provider.revision == revisionBefore &+ 1)
    }

    @Test("AppIconProvider Tier 1 activation fallback skips invalidation when appearance is unchanged")
    @MainActor
    func activationFallbackIsNoOpWhenAppearanceUnchanged() async {
        let provider = AppIconProvider.shared
        let testPath = "/System/Applications/TextEdit.app"
        _ = await provider.loadIcon(for: testPath, size: 32)
        #expect(provider.cachedIcon(for: testPath, size: 32) != nil)

        let revisionBefore = provider.revision
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)

        #expect(provider.cachedIcon(for: testPath, size: 32) != nil)
        #expect(provider.revision == revisionBefore)
    }
}
