# AppLocker User Guide

[ English | [Tiếng Việt](USAGE-vi.md) ]

AppLocker is a native macOS security utility that intercepts application launches at the kernel level and requires authentication (Touch ID, Apple Watch, or system password) before execution.

---

## System Requirements

- **macOS Version**: macOS 14.0 (Sonoma) or later.
- **Hardware Architecture**: Apple Silicon (M1/M2/M3/M4) and Intel (`x86_64`).
- **System Integrity Protection (SIP)**: Must be **disabled** if running a local or unsigned Endpoint Security System Extension without a paid Apple Developer provisioning profile.

---

## Initial Setup

### 1. Disable System Integrity Protection (SIP)
1. Shut down your Mac completely.
2. Boot into **Recovery Mode**:
   - **Apple Silicon (M1/M2/M3/M4)**: Press and hold the **Power button** until *"Loading startup options"* appears -> select **Options > Continue** -> open **Utilities > Startup Security Utility** -> select your startup disk -> choose **Reduced Security**.
   - **Intel Macs**: Hold `⌘ + R` immediately after powering on until the Apple logo appears.
3. From the top menu bar, open **Utilities > Terminal**.
4. Run:
   ```bash
   csrutil disable
   ```
5. Restart your Mac.

### 2. Enable the System Extension
1. Drag `AppLocker.app` into `/Applications` and launch it.
2. When prompted, allow the System Extension installation.
3. Open **System Settings > Privacy & Security**.
4. Scroll to the **Security** section and click **Allow** next to the software prompt for developer *"Tran Phuong"*.

---

## Managing Locked Applications

Open the management window at any time by clicking the **AppLocker** icon in the macOS menu bar and choosing **Manage the application list…** (or pressing `⌃ + ⇧ + ⌘ + L`).  
*(Note: Opening the management window requires authentication.)*

<div align="center">
  <img src="images/screenshots/screenshot-main.png" width="80%" alt="Main Management Dashboard" />
  <p><i>Main locked applications management window</i></p>
</div>

### Locking an Application
1. In the main AppLocker window, click the **`+`** button in the toolbar.
2. Select apps from the **Applications** or **System Applications** list.
3. Alternatively, click **Select Other Applications…** to choose any custom `.app` bundle via Finder.
4. Click **Lock** to enforce protection.

### Unlocking an Application
1. Click the **`-` (Remove)** button next to the app in your locked list.
2. The app is moved into the **Unlock Waiting List**.
3. Click the notification bar at the bottom (*"Waiting to unlock N application(s)..."*).
4. Review the queue and click **Unlock** to confirm removal.

---

## Launching a Locked Application

1. Open any locked application as usual (via Finder, Dock, Spotlight, or Launchpad).
2. AppLocker intercepts and suspends the process at the kernel level before any window renders.
3. An authentication prompt appears requesting **Touch ID**, **Apple Watch**, or your **macOS password**:
   - **Single-App Authentication**: Shown when launching one locked application.
   - **Batch Authentication**: Shown when multiple locked applications launch together, grouping them into a single approval step.
4. On approval, the process resumes (`SIGCONT`). On cancellation or failure, the process is terminated (`SIGKILL`).

| Single-App Authentication | Batch Authentication |
| :---: | :---: |
| <img src="images/screenshots/screenshot-auth.png" width="380" alt="Single-App Authentication Dialog" /> | <img src="images/screenshots/screenshot-mutiple-auth.png" width="380" alt="Batch Authentication Dialog" /> |

---

## Menu Bar Controls & Shortcuts

<div align="center">
  <img src="images/screenshots/screenshot-menubar.png" width="50%" alt="Menu Bar Access" />
  <p><i>Quick actions from the macOS Menu Bar</i></p>
</div>

| Default Shortcut | Menu Action | Description |
| :--- | :--- | :--- |
| `⌃ + ⇧ + ⌘ + L` | **Manage the application list…** | Opens the app list manager (requires authentication). |
| `⌃ + ⌥ + ⌘ + L` | **Resume Protection** | Re-enables lock protection (only shown and active when protection is paused). |
| `⌘ + ,` | **Settings…** | Opens Settings for shortcuts, notifications, updates, and appearance. |
| — | **Check for Updates…** | Manually checks for application updates. |
| — | **About AppLocker** | Displays the app version and developer information. |
| — | **Uninstall AppLocker…** | Deauthorizes the system extension, unregisters the background agent, clears configs for all users, and moves AppLocker to Trash. |
| `⌥` (Hold) | **Reset AppLocker…** | Resets settings and clears the locked applications list for the current user (requires authentication). |

> [!TIP]
> **Customizing Shortcuts**: You can customize or restore default global hotkeys at any time in **Settings (`⌘,`) -> General -> Keyboard Shortcuts**.

---

## Uninstallation

To cleanly remove AppLocker, its System Extension, background agent, and saved configurations:

### Recommended (Automatic Uninstall)
1. Click the **AppLocker** icon in the macOS menu bar.
2. Select **Uninstall AppLocker…**.
3. Confirm the prompt. AppLocker will automatically:
   - Deauthorize and unload the Endpoint Security System Extension (requires admin authorization).
   - Unregister the background agent (`SMAppService`).
   - Remove configuration files under `/Users/Shared/AppLocker` for all users.
   - Move `AppLocker.app` to the Trash.

### Manual Cleanup
If you already deleted `AppLocker.app` manually:
1. Remove residual configuration files (and any legacy LaunchAgent plist from older versions, if present):
   ```bash
   sudo rm -rf /Users/Shared/AppLocker
   rm -f ~/Library/LaunchAgents/com.TranPhuong319.AppLocker.agent.plist
   ```
2. *(Optional)* Re-enable System Integrity Protection (SIP) if you no longer need it disabled:
   - Boot into **Recovery Mode** -> **Utilities > Terminal**.
   - Run `csrutil enable` and restart your Mac.

---

## Troubleshooting & Reset

### System Extension Blocked
- Verify SIP is disabled (`csrutil status` in Terminal outputs `System Integrity Protection status: disabled.`).
- Open **System Settings > Privacy & Security** and allow the System Extension under **Security**.

### Reset Configuration
> [!WARNING]
> Resetting AppLocker permanently clears settings and the locked applications list for the **current user**. (To wipe configurations across all users, use **Uninstall AppLocker…**.)

To restore AppLocker to its default state:
1. Hold `⌥` while clicking the **AppLocker** menu bar icon.
2. Click **Reset AppLocker…** and authenticate.
3. Or manually remove your user configuration folder under `/Users/Shared/AppLocker/<UID>` (or all configurations with `sudo rm -rf /Users/Shared/AppLocker`).
