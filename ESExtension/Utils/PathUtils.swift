//
//  PathUtils.swift
//  ESExtension
//
//  Created by Doe Phương on 29/12/25.
//

import Darwin
import EndpointSecurity
import Foundation
import os

// Safely extract string from es_string_token_t structure (not guaranteed to be null-terminated).
func string(from token: es_string_token_t) -> String? {
    guard let dataPtr = token.data, token.length > 0 else { return nil }
    let rawPtr = UnsafeRawPointer(dataPtr).assumingMemoryBound(to: UInt8.self)
    let buffer = UnsafeBufferPointer(start: rawPtr, count: Int(token.length))
    return String(bytes: buffer, encoding: .utf8)
}

// Safely extract path from es_file_t pointer.
func safePath(fromFilePointer filePtr: UnsafePointer<es_file_t>?) -> String? {
    guard let filePtr = filePtr else { return nil }
    return string(from: filePtr.pointee.path)
}

// Safely extract executable path for a given PID.
func processPath(for pid: pid_t) -> String? {
    guard pid > 0 else { return nil }
    var pathBuffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
    let length = proc_pidpath(pid, &pathBuffer, UInt32(MAXPATHLEN))
    guard length > 0 else { return nil }
    return String(bytes: pathBuffer.prefix(Int(length)), encoding: .utf8)
}

// Safely extract command-line arguments from exec event.
func execArguments(for execEvent: UnsafePointer<es_event_exec_t>) -> [String] {
    let count = es_exec_arg_count(execEvent)
    guard count > 0 else { return [] }
    var args: [String] = []
    let maxCount = min(count, 16)
    args.reserveCapacity(Int(maxCount))
    for index in 0..<maxCount {
        let argToken = es_exec_arg(execEvent, index)
        if let arg = string(from: argToken) {
            args.append(arg)
        }
    }
    return args
}

// Safely normalize APFS Firmlink path (e.g. stripping /System/Volumes/Data prefix).
func normalizeFirmlinkPath(_ path: String) -> String {
    let dataPrefix = "/System/Volumes/Data"
    if path.hasPrefix(dataPrefix) {
        let remainder = String(path.dropFirst(dataPrefix.count))
        return remainder.hasPrefix("/") ? remainder : "/" + remainder
    }
    return path
}

extension ESManager {
    // Compute app bundle name for an exec path (best-effort).
    func computeAppName(forExecPath path: String) -> String {
        let fileURL = URL(fileURLWithPath: path)
        let bundleURL = fileURL.enclosingAppBundleURL
        if bundleURL.pathExtension.lowercased() == "app" {
            let bundle = Bundle(url: bundleURL)
            let name = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
            return name ?? bundleURL.deletingPathExtension().lastPathComponent
        }
        return fileURL.deletingPathExtension().lastPathComponent
    }

    func resolveSenderInfo(
        senderPath: String,
        responsibleAuditToken: audit_token_t?
    ) -> (displayName: String, responsiblePath: String) {
        let responsiblePid = responsibleAuditToken.map { audit_token_to_pid($0) } ?? 0
        let responsiblePath = processPath(for: responsiblePid)
        let displayName: String = if let respPath = responsiblePath, respPath.contains(".app") {
            computeAppName(forExecPath: respPath)
        } else if senderPath.starts(with: "/") {
            computeAppName(forExecPath: senderPath)
        } else {
            senderPath
        }
        return (displayName, responsiblePath ?? "")
    }

    // MARK: - Protected Paths & Verification

    /// Checks if path IS or IS INSIDE /Users/Shared/AppLocker
    func isInsideProtectedFolder(_ rawPath: String) -> Bool {
        let path = normalizeFirmlinkPath((rawPath as NSString).standardizingPath)
        return path == "/Users/Shared/AppLocker" || path.hasPrefix("/Users/Shared/AppLocker/")
    }

    func isProtectedConfigPath(_ rawPath: String) -> Bool {
        let path = normalizeFirmlinkPath((rawPath as NSString).standardizingPath)
        return (path.hasPrefix("/Users/Shared/AppLocker/") && path.hasSuffix("/config.plist"))
            || path == "/Users/Shared/AppLocker/config.plist"
    }

    func isAppBundlePath(_ rawPath: String) -> Bool {
        let path = normalizeFirmlinkPath((rawPath as NSString).standardizingPath)
        if path == "/Applications/AppLocker.app" || path.hasPrefix("/Applications/AppLocker.app/") {
            return true
        }
        let dynamicPaths = stateLock.withLock { protectedDynamicAppBundlePaths }
        return dynamicPaths.contains { bundlePath in
            path == bundlePath || path.hasPrefix(bundlePath + "/")
        }
    }
}
