# Optional diagnostics for system Spaces logs

**Status: a manual research tool.** WindowHarbor works without this profile. Accessibility
access, the local `trace.log`, `Archive Diagnostic Logs…` and `--record-topology` do not
require exposing private system logs. The profile is not part of the `.app` or the ZIP
download, and the app never offers it.

The local WindowHarbor trace and its diagnostic archive are usually enough. The archive is
not anonymous and is not sent automatically. What it contains and how to share it
voluntarily are described in [Local diagnostic archives](local-archives.md). This page is
only for a developer who wants a separate session to study how the macOS WindowManager,
Dock and Spaces behave.

## What the setting covers

[WindowHarbor-Extended-Logs.mobileconfig](WindowHarbor-Extended-Logs.mobileconfig) turns on
`System.Enable-Private-Data = true`. **Private data is then written to the unified logs of
the whole system**, not only those of WindowHarbor or Spaces. The profile also keeps debug
messages from WindowManager, Dock and SkyLight.

The system-wide reach of this key is confirmed by
[Apple's official schema](https://github.com/apple/device-management/blob/release/mdm/profiles/com.apple.system.logging.yaml).
Depending on what apps and macOS log, the system logs may contain sensitive user data. The
local WindowHarbor archive does not collect this system stream automatically.

## Manual installation for a research session

1. Decide that the study really needs unredacted system logs, and choose a limited
   diagnostic session.
2. From the repository root, open the profile:

   ```sh
   open docs/diagnostics/WindowHarbor-Extended-Logs.mobileconfig
   ```

3. In **System Settings → General → Device Management**, check the profile
   **WindowHarbor Extended Spaces Logging** and confirm the installation yourself.
4. To watch the system stream, run:

   ```sh
   /usr/bin/log stream --style compact --debug --predicate 'subsystem IN {"com.apple.windowmanagement", "com.apple.dock.spaces", "com.apple.dock", "com.apple.SkyLight"}'
   ```

The profile and the command describe a tool. They are not a report on verified
compatibility with every macOS version. Record the compatibility of each research session
together with the OS version and the actual result.

## Ending the session and earlier installations

Stop the `log stream` command, then remove **WindowHarbor Extended Spaces Logging** in
**System Settings → General → Device Management**. This also applies to a profile installed
through an earlier version of the app: updating WindowHarbor does not remove it. The app
does not manage installed system profiles.

Removing the profile ends the effect of its settings. Messages that were already recorded,
and saved copies of logs, do not become anonymous afterwards. Before sharing any research
material, check what it contains and remove sensitive data.
