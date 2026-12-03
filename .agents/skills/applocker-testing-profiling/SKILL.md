---
name: applocker-testing-profiling
description: >-
  Runbook for testing and profiling AppLocker and ESExtension using Xcode Sanitizers,
  Instruments (xctrace), CLI heap tools (leaks/vmmap), and Unified Logging. Use when
  running TSan/ASan/UBSan test passes, profiling AppLocker with Instruments, inspecting
  ESExtension logs, or writing XPC/async unit tests.
---

# AppLocker Testing & Profiling Runbook

## 1. Multi-Pass Unit & Sanitizer Testing

Run `swiftlint lint --strict`, verify the `AppLocker` target builds (`BuildProject` or `xcodebuild build`), then run `AppLockerTests` across three isolated passes:

1. **Baseline + Coverage**:
   `xcodebuild test -scheme AppLocker -destination 'platform=macOS' -only-testing:AppLockerTests -resultBundlePath /tmp/applocker_baseline.xcresult`
   Inspect with `xcrun xccov view --report --only-targets /tmp/applocker_baseline.xcresult`.
2. **Thread Sanitizer (TSan)**:
   `xcodebuild test -scheme AppLocker -destination 'platform=macOS' -enableThreadSanitizer YES -only-testing:AppLockerTests`
3. **ASan + UBSan** (never combine with TSan):
   `xcodebuild test -scheme AppLocker -destination 'platform=macOS' -enableAddressSanitizer YES -enableUndefinedBehaviorSanitizer YES -only-testing:AppLockerTests`
   - **Swift Testing `-only-testing` Granularity**: Filter at the Suite/Struct level (`-only-testing:AppLockerTests/<StructName>`); appending a `@Test` function name runs `0 tests` in `xcodebuild`.

## 2. Instruments (`xctrace`) & Live Memory / Log Tools

- **Post-Action vs. `ESTamper` Trap**: `AppLocker.xcscheme` `PostActions` runs `rm -rf /Applications/AppLocker.app` and `ditto`. When a Release `ESExtension` is `[activated enabled]`, `ESTamper` denies both (`SELF_PROT DENY` + `SecCodeCheckValidity status=-67050`) and blocks updating `/Applications/AppLocker.app`.
  - On Debug `ESExtension` builds, `AppLocker.xcscheme` `PostActions` temporarily bypasses and restores protection around `killall`/`rm -rf`/`ditto` via:
    `notifyutil -p com.TranPhuong319.AppLocker.ESExtension.debug.tamper.bypass` and `...restore` (with a `sleep 0.1` delivery margin and `trap ... EXIT`). On Release `ESExtension`, no bypass flag exists.
- **Profiling Running `AppLocker`**:
  - Live `--attach` works for `Time Profiler` and `Swift Concurrency` when `/Applications/AppLocker.app` is a Debug build (`com.apple.security.get-task-allow`), e.g.:
    `xcrun xctrace record --template "Time Profiler" --attach AppLocker --time-limit 10s --output /tmp/tp.trace`
  - `Allocations`/`Leaks` templates via `--attach` do not record heap tables without launch DYLD interposition; check live heap directly with `/usr/bin/leaks AppLocker` and `/usr/bin/vmmap -summary AppLocker`.
- **Unified Logging in `zsh`**: Always invoke `/usr/bin/log` (avoid shell builtin `log`):
  `/usr/bin/log show --info --debug --predicate 'subsystem BEGINSWITH "com.TranPhuong319.AppLocker"' --last 30m --style compact` (or `/usr/bin/log stream --style compact --level debug --predicate 'subsystem BEGINSWITH "com.TranPhuong319.AppLocker"'` for live tracing). Pass `--info --debug` explicitly because `/usr/bin/log show` omits `.info`/`.debug` events (`[ESConfig]`, `[Bootstrap]`) by default, and prefer live `log stream` when validating `.info`/`.debug` paths since macOS evicts older volatile buffer entries.
- **Verify Release vs. Debug Before Testing `#if !DEBUG` Flows**: Before treating `/Applications/AppLocker.app` runs as Release handover/agent tests (`handoverToLaunchdIfManual()`, `manageAgent()`, `checkAndMoveToApplications()`), check `ls -la /Applications/AppLocker.app/Contents/MacOS/` and confirm `AppLocker.debug.dylib` is absent.
- **Live CDHash Self-Healing & `codesign` Test Bundles**:
  - Editing `config.plist` externally while `AppLocker` is running does not trigger `updateCDHashIfNeeded` (`LockES` only loads `config.plist` once in `bootstrap()`, and restarting `AppLocker` runs `verifyAndHealLockedCDHashes()` before Touch ID). Test live `Auto-healing CDHash` by keeping `AppLocker` running and re-signing a scratch `.app` copy on disk.
  - `cp -R` copies often carry Finder/resource-fork detritus that causes `codesign --force --sign -` to fail; copy with `ditto --norsrc <src.app> <dst.app>` (or run `xattr -cr <dst.app>`) before `codesign --force --sign - --deep <dst.app>`.
- **`ESExtension` Constraints**: Both `ESTamper` and `evaluateSelfDefenseSignal` run in Debug and Release; in Debug, toggle bypass via `notifyutil -p com.TranPhuong319.AppLocker.ESExtension.debug.tamper.bypass` / `...restore`. Never ship `ESExtension.xcscheme` (`TSan` + `NSZombieEnabled`) for real workloads—kernel `AUTH_*` delays trip `ESSafetyValve` deadlines.
- **Debugging Under Xcode with `KeepAlive` LaunchAgent / Guardian**: When `com.TranPhuong319.AppLocker.agent` (`KeepAlive.SuccessfulExit = false`) is registered, quit `AppLocker` cleanly (`Cmd+Q` / Menu Bar Quit -> `exitStat == 0`) before `Cmd+R` and when finishing debug instead of `Cmd+.` Stop or `killall`. Abnormal exit (`stat != 0`) triggers a ~10s `launchd` respawn / `ESExtension` Guardian kickstart with `LAUNCHED_BY_LAUNCHD=1`, whose `enforceSingleInstance()` terminates the active Xcode LLDB session.

## 3. Unit Test Authoring Guardrails

- **`AppLockerTests` Target Membership (No `@testable import AppLocker`)**: `AppLockerTests` compiles selected source files directly via `project.pbxproj` rather than importing the app module. Before referencing any app symbol in a test, verify its file is a member of `AppLockerTests` (do not pull `AppDelegate`-coupled files into `AppLockerTests`), and always add new test files with `XcodeWrite` so target membership stays synced.
- **Unresumed `ESXPCClient` Connections**: `connectionFactory` passed to `ESXPCClientConfiguration` MUST return an unresumed `NSXPCConnection` (`ESXPCClient.attemptConnect()` calls `conn.resume()`; resuming twice crashes `xctest`).
- **Deterministic Async Assertions**: Under `TSan`/`ASan+UBSan`, poll for concrete post-operation state (e.g., expected item content) instead of `Task.yield()` or `!store.isLoading` after unstructured `Task` launches like `reload()`.
- **Prefer Real System APIs Over Debug Bypasses**:
  - For XPC signature tests, inject `ESManager.connectionRequirementOverride = try EndpointSecurityTestSupport.selfDesignatedRequirement()` (`SecCodeCopySelf` -> `SecCodeCopyStaticCode` -> `SecCodeCopyDesignatedRequirement`) for accept cases and leave `nil` (`mainAppRequirement`) for reject cases instead of closure mocks.
  - Validate Apple Telephony against `/System/Applications/FaceTime.app/Contents/MacOS/FaceTime` (SSV has no `/System/Volumes/Data/System/Applications/...` mirror), and build signed helper binaries by copying `/bin/sleep` + `codesign --force` rather than invoking `/usr/bin/clang`.
  - Prefer `ESManager.selfAuditToken()` or `ESManager.auditToken(for:)` on spawned `/bin/sleep` processes over manual `audit_token_t` structs; use `EndpointSecurityTestSupport.makeSyntheticAuditToken(...)` only for dead PIDs, cross-UID isolation, or recycled `pidversion`s. Tests asserting `isPathAllowedForUID` must use a spawned child PID (`!= getpid()`), because `ESEventAuthFile.isAuthorized` short-circuits `getpid()` to allow.
- **Real `Process` Termination & `OSLogStore` Runner Limits**:
  - When testing `LaunchBootstrapPolicy.terminateWithFallback` / `Darwin.kill(pid, 0)` on child `Process`es, reap asynchronously via `Task.detached { targetProc.waitUntilExit() }` (`DispatchGroup.wait()` is unavailable in Swift 6 `async` contexts) so zombies do not keep `kill(pid, 0) == 0`, and await a `Pipe` `READY` signal before sending `SIGTERM` to `trap '' TERM` shells.
  - Do not write `OSLogStore(scope: .currentProcessIdentifier)` or `.system` roundtrip tests inside `xctest` (`OSLogStore` yields `<compose failure [missing precomposed log]>` with empty `subsystem` under `xctest`/`swift -e`); keep `LogStore`/`ActivityStore` tests on injected `AppLogEntry` closures and inspect live logs with `/usr/bin/log`.
