<div align="center">

  <img width="160" height="160" alt="AppLocker Icon" src="docs/images/Icon.png" />

  # AppLocker

  **Kernel-Level Privacy Protection & Application Locking for macOS**

  [![CI](https://github.com/TranPhuong319/AppLocker/actions/workflows/main.yml/badge.svg)](https://github.com/TranPhuong319/AppLocker/actions/workflows/main.yml)
  ![Version](https://img.shields.io/github/v/release/TranPhuong319/AppLocker)
  [![Beta Release](https://img.shields.io/github/v/release/TranPhuong319/AppLocker?include_prereleases&label=beta)](https://github.com/TranPhuong319/AppLocker/releases)
  ![Downloads](https://img.shields.io/github/downloads/TranPhuong319/AppLocker/total)
  ![Platform](https://img.shields.io/badge/platform-macOS%2014.0%2B-blue?logo=apple)
  ![Swift](https://img.shields.io/badge/Swift-6.0%2B-orange?logo=swift)
  ![License](https://img.shields.io/badge/license-Apache%202.0-green)

</div>

<p align="center">
  <b>Languages:</b>
  English |
  <a href="docs/README-vi.md">Tiếng Việt</a>
</p>

---

## Live Demo

<div align="center">
  <img src="docs/gif/demo.gif" alt="AppLocker Live Demo" width="85%" style="border-radius: 12px; box-shadow: 0 8px 24px rgba(0,0,0,0.2);" />
  <p><i>Instant kernel interception with Touch ID authentication and batch unlocking</i></p>
</div>

---

## The Story Behind AppLocker

> *"I'm 15 years old. When lending my Mac to friends or classmates, I needed a reliable way to keep personal data and private apps protected, since macOS has no built-in per-app lock."*

Starting with zero prior experience in systems programming, I studied Apple's **Endpoint Security** framework and **POSIX signal handling** (drawing architectural inspiration from open-source tools like Google Santa). With that foundation, I partnered with AI coding agents to build the Swift codebase, harden the security boundaries, and debug edge cases across macOS releases.

---

## Key Features

- **Zero Binary Modification**: Locks any application without altering its executable or breaking its code signature.
- **Kernel-Level Interception**: Uses Apple's **Endpoint Security** framework (`NOTIFY_EXEC`, `AUTH_SIGNAL`, and `AUTH_FILE`) inside a root System Extension daemon.
- **POSIX Process Freezing**: Suspends target launches with `SIGSTOP` before any window renders, resuming with `SIGCONT` on approval or terminating with `SIGKILL` on denial.
- **Biometric & System Authentication**: Supports Touch ID, Apple Watch, and system password authentication via `LocalAuthentication`.
- **Intelligent Batch Authentication**: Groups multiple locked applications launched together into a single authentication flow.
- **Built-in Anti-Tampering**: Blocks unauthorized termination/resume signals (`SIGKILL`, `SIGSTOP`, `SIGCONT`) targeting protected processes or the security daemon, and guards configuration files from unauthorized edits.
- **Native macOS Interface**: Built with SwiftUI and AppKit, supporting Dark Mode and localization (`en`, `vi`).
- **Low-Footprint Performance**: Uses `NSCache`-backed icon loading (`AppIconProvider`), debounced Spotlight discovery (`NSMetadataQuery`), and `@MainActor`-isolated UI state.

---

## Interface Showcase

| Main Dashboard | Single-App Authentication |
| :---: | :---: |
| <img src="docs/images/screenshots/screenshot-main.png" width="460" alt="Main Dashboard" /> | <img src="docs/images/screenshots/screenshot-auth.png" width="460" alt="Single-App Authentication" /> |
| **Manage & Configure Locked Applications** | **Touch ID / Password Interception Dialog** |

| Batch Authentication | Menu Bar Quick Access |
| :---: | :---: |
| <img src="docs/images/screenshots/screenshot-mutiple-auth.png" width="460" alt="Batch Authentication" /> | <img src="docs/images/screenshots/screenshot-menubar.png" width="460" alt="Menu Bar Access" /> |
| **Simultaneous Multi-App Queue Processing** | **Status & Quick Actions Menu** |

---

## System Architecture

AppLocker is structured into three decoupled layers:

1. **`AppLocker` (Main Application)**: User-space UI (SwiftUI + AppKit) managing per-user configurations, `LocalAuthentication`, Menu Bar controls, and Batch Auth prompts on `@MainActor`.
2. **`ESExtension` (Endpoint Security Daemon)**: Privileged System Extension running as root. Handles `NOTIFY_EXEC`, `NOTIFY_EXIT`, and anti-tamper events (`AUTH_SIGNAL`, `AUTH_FILE`).
3. **`Shared` (Core & IPC)**: Defines XPC protocols (`ESAppProtocol`, `ESXPCProtocol`), code signature validation (`CodeSignatureValidator`), CDHash extraction (`CDHashHelper`), and unified logging (`os.Logger`).

### Interception Flow

```mermaid
sequenceDiagram
    autonumber
    actor User
    participant TargetApp as Blocked App (e.g. Safari)
    participant Kernel as macOS Kernel / ES Subsystem
    participant ESExt as ESExtension (Root Daemon)
    participant AppLocker as AppLocker (Main App)

    User->>TargetApp: Launch App
    TargetApp->>Kernel: execve()
    Kernel->>ESExt: NOTIFY_EXEC Event (PID > 0 & CDHash available)
    ESExt->>TargetApp: POSIX kill(PID, SIGSTOP) [Process Frozen]
    ESExt->>AppLocker: XPC notifyBlockedExec(name, path, cdhash, pid)
    AppLocker->>User: Prompt Touch ID / Password (BatchAuthView)
    alt Authentication Approved
        User->>AppLocker: Touch ID Success
        AppLocker->>ESExt: XPC processPendingApps(approvedPIDs, rejectedPIDs, rejectionReason)
        ESExt->>TargetApp: POSIX kill(PID, SIGCONT) [Process Resumed]
    else Authentication Rejected / Timeout
        AppLocker->>ESExt: XPC processPendingApps(approvedPIDs, rejectedPIDs, rejectionReason)
        ESExt->>TargetApp: POSIX kill(PID, SIGKILL) [Process Terminated]
    end
```

### Security & Anti-Tampering

- **Signal Interception & Anti-Tamper (`AUTH_SIGNAL`)**: Intercepts and denies unauthorized external POSIX signals (`SIGCONT`, `SIGKILL`, `SIGSTOP`) aimed at suspended target apps, `ESExtension`, or `AppLocker`.
- **Configuration Protection (`AUTH_FILE`)**: Guards `/Users/Shared/AppLocker` against unauthorized modification or deletion by external processes.
- **XPC Caller Verification**: Every XPC connection between `AppLocker` and `ESExtension` validates the caller's `audit_token`, code signature, and CDHash via Apple's `Security` framework (`SecCodeCopyGuestWithAttributes` + `SecCodeCheckValidity`).

---

## System Requirements

- **Operating System**: macOS 14.0 (Sonoma) or later.
- **Architecture**: Apple Silicon (M1/M2/M3/M4) and Intel (`x86_64`).

> [!NOTE]
> **Entitlements Notice**: Apple requires a paid **Apple Developer Program** membership and explicit entitlement approval for `com.apple.developer.endpoint-security.client`.
>
> For local development and open-source testing without a signed Endpoint Security provisioning profile, **System Integrity Protection (SIP)** must be disabled (`csrutil disable` in Recovery Mode for Intel, or Reduced Security + `csrutil disable` for Apple Silicon) so macOS allows the System Extension to register.

---

## Installation & Usage

### Option 1: Download Pre-built Release
1. Download the latest `.dmg` from [Releases](https://github.com/TranPhuong319/AppLocker/releases).
2. Drag **AppLocker.app** into `/Applications`.
3. Launch the app and follow the on-screen setup to approve the System Extension.
4. See the [User Guide](docs/USAGE.md) for setup, shortcuts, troubleshooting, and uninstallation details.

### Option 2: Build from Source
```bash
git clone https://github.com/TranPhuong319/AppLocker.git
cd AppLocker
open AppLocker.xcodeproj
```
1. Select the `AppLocker` scheme in Xcode.
2. Build and run with `Command + R`.

---

## Author

**Trần Phương**
- GitHub: [@TranPhuong319](https://github.com/TranPhuong319)
- Facebook: [@TranPhuong2504](https://facebook.com/tranphuong2504)

*Special thanks to Google's [Santa](https://github.com/google/santa) project for reference patterns on macOS Endpoint Security architecture.*

---

## License

This project is licensed under the **Apache License 2.0** — see [LICENSE](LICENSE) for details.
