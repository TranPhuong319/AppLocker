# Endpoint Security Self-Defense, Tamper & Policy Rules

## 1. AUTH Event Deadline Safety Valve (`ESSafetyValve`)
- `AUTH_*` events (`ESAuthorizer` `AUTH_SIGNAL`, `ESTamper` `AUTH_OPEN`/`CREATE`/`UNLINK`/`RENAME`/`TRUNCATE`/`SETFLAGS`/`EXCHANGEDATA`/`CLONE`/`LINK` — both active in Debug and Release) race `authorizationProcessingQueue` against `emergencyTimerQueue` using `ESSafetyValve` and respond `ES_AUTH_RESULT_DENY` if the kernel deadline budget is reached.
- All write-intent/mutation `ALLOW` paths in `ESEventAuthFile*` (including `AUTH_CREATE`, which does not support ES caching per `ESTypes/ESMessage.h`) must pass `cache: false` so Debug bypass toggles take effect immediately.

---

## 2. Fail-Closed Policy & Untrusted Darwin Notifications (`ESEventNotifyExec+Policy.swift`)
- Never read or trust unprivileged Darwin notification state (`notify_get_state`, e.g., `com.apple.sharing.activity-level-changed`) directly inside `ESExtension` to authorize execution bypasses.
- Runtime bypass state (`incomingCallActiveByUID`) must be pushed by the code-signature-verified Main App over XPC per caller UID, and opt-in bypasses (`allowIncomingCallsByUID` / `allowIncomingCalls`) must default fail-closed to `false`.

---

## 3. Self-Defense, Bundle Paths & Daemon Verification
- **Audit Token Verification in File Auth**: `ESEventAuthFile.isAuthorized` must verify `isMainAppTarget` (`pidversion` + `CodeSignatureValidator`), never raw PID equality alone.
- **Per-UID Folder & Bundle Mutation Coverage**: `isPathAllowedForUID` blocks non-root writes/deletes on `/Users/Shared/AppLocker` root and unrecognized subpaths (restricting legacy `config.plist` cleanup to main app).
  - Subscribe `ESTamper` to `ES_EVENT_TYPE_AUTH_CREATE` (new symlink/file creation via `dir + filename`) and `ES_EVENT_TYPE_AUTH_SETFLAGS` (`chflags uchg`/`nouchg`).
  - In `AUTH_LINK`, enforce protection on **both** target (`dir + target_filename`) and `source` (`isInsideProtectedFolder(secondary)`) so unauthorized processes cannot hardlink protected configs out to `/tmp`.
  - Cover `AUTH_RENAME` destination dir/path and `AUTH_CLONE` (`target_dir + target_name` + bundle `source`), and dynamically allowlist valid `/Applications/.../AppLocker.app` install paths via `ESTamper.addAllowlistPath`.
- **Restarting `ESExtension` in Real Tests**: `AUTH_SIGNAL` blocks `kill` even under `sudo`; restart the daemon via `sudo launchctl kickstart -k system/endpoint-security.com.TranPhuong319.AppLocker.ESExtension`.
- **Debug-Only Tamper Bypass Toggle (`#if DEBUG`)**: `ESTamper` (`isAuthorized`) and `evaluateSelfDefenseSignal` honor `ESManager.isDebugTamperBypassed` (`stateLock`-guarded, absent in Release) toggled cross-UID via Darwin notifications (`com.TranPhuong319.AppLocker.ESExtension.debug.tamper.bypass` / `...restore`). Keep `CodeSignatureValidator.xcodeAppleRequirement` in `evaluateSelfDefenseSignal` (`#if DEBUG`) so Xcode/LLDB/Instruments signals work without prior scripts.
