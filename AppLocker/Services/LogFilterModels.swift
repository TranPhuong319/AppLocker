//
//  LogFilterModels.swift
//  AppLocker
//
//  Created by Doe Phương on 30/9/25.
//

import Darwin
import Foundation
import OSLog
import SwiftUI
import AppKit

// MARK: - Log Time Range

enum LogTimeRange: String, CaseIterable, Identifiable {
    case currentSession = "Current Session"
    case lastHour = "Last Hour"
    case last6Hours = "Last 6 Hours"
    case last24Hours = "Last 24 Hours"
    case last7Days = "Last 7 Days"
    case all = "All Time"

    var id: String { rawValue }

    var displayName: LocalizedStringKey {
        switch self {
        case .currentSession: return "Current Session"
        case .lastHour: return "Last Hour"
        case .last6Hours: return "Last 6 Hours"
        case .last24Hours: return "Last 24 Hours"
        case .last7Days: return "Last 7 Days"
        case .all: return "All Time"
        }
    }

    private static let sessionStartTime: Date = {
        var proc = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &proc, &size, nil, 0) == 0 else {
            return Date().addingTimeInterval(-5.0)
        }
        let sec = Double(proc.kp_proc.p_starttime.tv_sec)
        let usec = Double(proc.kp_proc.p_starttime.tv_usec) / 1_000_000.0
        return Date(timeIntervalSince1970: sec + usec).addingTimeInterval(-5.0)
    }()

    var since: Date {
        let now = Date()
        switch self {
        case .currentSession: return Self.sessionStartTime
        case .lastHour: return now.addingTimeInterval(-3600)
        case .last6Hours: return now.addingTimeInterval(-6 * 3600)
        case .last24Hours: return now.addingTimeInterval(-86400)
        case .last7Days: return now.addingTimeInterval(-7 * 86400)
        case .all: return .distantPast
        }
    }
}

// MARK: - Log Subsystem Filter

enum LogSubsystemFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case mainApp = "Main App"
    case esExtension = "ES Extension"

    var id: String { rawValue }

    var displayName: LocalizedStringKey {
        switch self {
        case .all: return "All Processes"
        case .mainApp: return "Main App"
        case .esExtension: return "ES Extension"
        }
    }

    var subsystemPrefix: String? {
        switch self {
        case .all: return nil
        case .mainApp: return "com.TranPhuong319.AppLocker"
        case .esExtension: return "com.TranPhuong319.AppLocker.ESExtension"
        }
    }
}

// MARK: - Log Level Filter

enum LogLevelFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case info = "Info"
    case debug = "Debug"
    case notice = "Notice"
    case error = "Error"
    case fault = "Fault"

    var id: String { rawValue }

    var displayName: LocalizedStringKey {
        switch self {
        case .all: return "All Levels"
        case .info: return "Info"
        case .debug: return "Debug"
        case .notice: return "Notice"
        case .error: return "Error"
        case .fault: return "Fault"
        }
    }

    var shortTag: String {
        switch self {
        case .all: return ""
        case .info: return "INFO"
        case .debug: return "DEBUG"
        case .notice: return "NOTICE"
        case .error: return "ERR"
        case .fault: return "FAULT"
        }
    }

    var color: Color {
        switch self {
        case .fault: return Color(red: 0.85, green: 0.1, blue: 0.25)
        case .error: return .red
        case .notice: return .purple
        case .info: return .blue
        case .debug, .all: return Color(nsColor: .tertiaryLabelColor)
        }
    }
}

// MARK: - App Log Entry

struct AppLogEntry: Identifiable, Sendable {
    static let sharedTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    let id: UUID
    let date: Date
    let subsystem: String
    let category: String
    let level: OSLogEntryLog.Level
    let resolvedLevel: LogLevelFilter
    let message: String

    init(
        id: UUID = UUID(), date: Date, subsystem: String,
        category: String, level: OSLogEntryLog.Level, message: String
    ) {
        self.id = id; self.date = date; self.subsystem = subsystem
        self.category = category; self.level = level; self.message = message
        self.resolvedLevel = Self.resolveLevel(level: level)
    }

    var subsystemShort: String { subsystem.hasSuffix("ESExtension") ? "ESExt" : "App" }

    func formatted(dateFormatter: DateFormatter) -> String {
        let time = dateFormatter.string(from: date)
        let tag = "[\(subsystemShort)/\(category)] \(resolvedLevel.rawValue.uppercased())"
        return "\(time) \(tag): \(message)"
    }

    private static func resolveLevel(level: OSLogEntryLog.Level) -> LogLevelFilter {
        switch level {
        case .debug:
            return .debug
        case .info:
            return .info
        case .notice:
            return .notice
        case .fault:
            return .fault
        case .error:
            return .error
        default:
            return .info
        }
    }
}

// MARK: - Grouped Log Entry

struct GroupedLogEntry: Identifiable, Sendable {
    var id: UUID { entry.id }
    let entry: AppLogEntry
    let count: Int
}

// MARK: - Log Reader Actor

actor LogReader {
    static let shared = LogReader()
    private static let maxReturnedEntries = 2_000

    func query(since: Date, strictlyAfter: Bool) throws -> [AppLogEntry] {
        let store = try OSLogStore(scope: .system)
        let position = store.position(date: since)
        let predicate = NSPredicate(format: "subsystem BEGINSWITH %@", "com.TranPhuong319.AppLocker")
        let rawEntries = try store.getEntries(at: position, matching: predicate)
        let items: [AppLogEntry] = rawEntries.compactMap { entry -> AppLogEntry? in
            guard let logEntry = entry as? OSLogEntryLog else { return nil }
            if strictlyAfter ? (logEntry.date <= since) : (logEntry.date < since) { return nil }
            // Break Obj-C __NSCFString bridging so Swift string comparisons stay native UTF-8
            var message = String(logEntry.composedMessage)
            message.makeContiguousUTF8()
            var subsystem = String(logEntry.subsystem)
            subsystem.makeContiguousUTF8()
            var category = String(logEntry.category)
            category.makeContiguousUTF8()
            return AppLogEntry(
                date: logEntry.date,
                subsystem: subsystem,
                category: category,
                level: logEntry.level,
                message: message
            )
        }
        let sorted = items.sorted { $0.date < $1.date }
        if sorted.count > Self.maxReturnedEntries {
            return Array(sorted.suffix(Self.maxReturnedEntries))
        }
        return sorted
    }
}
