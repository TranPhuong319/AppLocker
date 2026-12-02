# XPC Protocol, Resilience & System Security

## XPC Protocol Design Rules

- **No Optional Method Overloading**: Avoid creating optional `@objc` method overloads with different parameter counts in `NSXPCInterface` protocols (e.g. `notifyBlockedExec(name:path:sha:)` vs `notifyBlockedExec(name:path:sha:pid:)`). Objective-C selector resolution may dispatch to the wrong fallback method and drop parameters.
- Keep XPC protocol definitions explicit, strict, and unambiguous.

---

## XPC Resilience & IPC Lifecycle Rules

- **Connection Invalidation & Auto-Reconnect**:
  - In `ESMachListener`'s `invalidationHandler`, remove the invalidated connection from `activeConnections` first and only clear matching `authenticatedMainAppsByUID` entries / trigger `handleMainAppDisconnect()` when no remaining active connection belongs to that PID (prevents overlapping same-PID reconnects from wiping active auth).
  - Never retain or reuse an `NSXPCConnection` once invalidated. Reset internal connection variables to `nil` in `invalidationHandler` so the next call lazily reinstantiates a healthy connection.
  - Clear `interruptionHandler` and `invalidationHandler` before calling `.invalidate()` to avoid recursive or dangling invalidation events.
  - Do NOT treat transient XPC invalidation/interruption as extension uninstallation (`isInstalled = false`); on `maxRetries` exhaustion, re-query `ExtensionInstaller.refreshStatus(reconnectIfEnabled: false)` rather than flipping installed state directly.
  - Keep `scheduleReconnectOnQueue` synchronous on `xpcQueue` (never re-dispatch `xpcQueue.async` inside it) and clear active/pending connections immediately on the same queue turn so simultaneous `invalidationHandler` and `remoteObjectProxyWithErrorHandler` failures never double-increment `retryCount`.
  - Track and cancel superseded reconnect timers (`DispatchWorkItem`) on `connect()`, `disconnect()`, and auth success; pass `immediate: true` only when an established connection dropped (`wasEstablished`), keeping backoff during handshake failures.
- **Safe Proxy Invocations**:
  - Always invoke remote proxies via `remoteObjectProxyWithErrorHandler:` or `synchronousRemoteObjectProxyWithErrorHandler:` to catch communication failures and timeouts proactively instead of failing silently.

---

## XPC Authentication & File Access Integrity

- **Cryptographic Caller Verification (`CodeSignatureValidator`)**:
  - `ESMachListener` validates incoming XPC connections via `CodeSignatureValidator.validateXPCConnection` (`mainAppRequirement`: bundle ID + project root certificate hash).
  - `ESManager.isCurrentConnectionAuthenticated()` verifies both `authenticatedConnections` membership and `NSXPCConnection.current()?.auditToken` (`pid` + `pidversion`) on every XPC method call to prevent PID recycling or port hijacking.
- **Strict Per-UID Isolation & Anti-IDOR**:
  - Track authenticated main app tokens per UID (`authenticatedMainAppsByUID`, `lastKnownMainAppsByUID`) and keep `pickAppConnection(forUID:)` strictly scoped without cross-UID fallback.
  - Enforce `callerUID == notification.uid` when processing or refreshing pending PIDs (`processPendingBatch`, `processPendingApps`, watchdog refresh) and scope incoming-call state (`incomingCallActiveByUID`) to `callerUID`.
- **Per-UID Config Persistence & Safe I/O**:
  - AppLocker is non-sandboxed and persists per-user lock configurations (paths, bundle IDs, CDHashes) in `/Users/Shared/AppLocker/<UID>/config.plist` (`UserConfig` / `ConfigStore`), guarded by `ESTamper` per-UID isolation in Release builds. Enforce sticky directory permissions `0o1777` on `/Users/Shared/AppLocker` (never `0o777`) and `0o755` on `/Users/Shared/AppLocker/<UID>`.
  - `LockES.lockedApps` is keyed by `.app` bundle path while `ESEventNotifyExec` reports the executable path inside the bundle; always normalize ES-reported paths with `URL(fileURLWithPath:).enclosingAppBundleURL.path` before indexing `lockedApps`. `ConfigStore.save` must return `Bool` and `LockES` must roll back in-memory mutations when persistence fails.
  - Symlink-safe config reads and legacy migration (`UserConfig.readRegularNonSymlinkData`) must reject symlinks/non-directories on the parent folder via `lstat` (`S_IFDIR`) and open the plist with `O_RDONLY | O_NOFOLLOW` + `fstat` (`S_IFREG`) instead of following symlinks via plain `Data(contentsOf:)`. Binary CDHash inspection uses `SecStaticCodeCreateWithPath` + `SecCodeCopySigningInformation` (`kSecCodeInfoCdHashes`) without loading multi-gigabyte binaries into RAM.
