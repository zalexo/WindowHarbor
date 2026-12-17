# Limits and what has been checked

Updated 17 December 2026. **Manual compatibility is not accepted yet.** A path that is
implemented is not a closed question: this page lists what does not work, what has been
checked and on what, and what must still be checked by hand. It is a working register, not a
statement that the product is ready. Passing tests do not turn the declared macOS 14 target
into a tested support matrix, and the [release scope](releases.md) is source code and arm64
development packages for testing.

The scenario that started the project is cable hot-unplug and replug. For the reporter, wake
works normally. Whether a fullscreen Space keeps its UUID has not been measured.

## What has been checked

The maintainer keeps the dated results of test runs in a private verification log.

| Environment / behavior | Evidence | Acceptance |
| --- | --- | --- |
| macOS 26.7.1 / 25G241, Swift 6.4, arm64 | Local tests and development packaging | Build and test evidence only |
| macOS 14 deployment target | `Package.swift` declares it | Runtime not exercised |
| Intel / x86_64 | The local build recognizes the architecture; no native run recorded; left out of test releases | Deferred; not accepted |
| Hosted macOS 15 CI | On 17 December 2026 the tests and the build passed on GitHub's macOS 15 runner. The app was not launched in normal mode and real Accessibility was not used | Build and test evidence only; no claim about real windows |
| Real AX / permission revoke and grant | No recorded controlled run | Not accepted |
| Cable hotplug / clamshell / repeated display transitions | Synthetic Engine cases; the reporter says wake works | General compatibility not accepted |
| Same-app ordinary and multiple fullscreen windows | Tests with stand-in AX and registry, including delayed arrivals and unchanged saved bytes | Selected Engine paths only |
| Same Space identity / Split View / preserved focus | No verified whole-Space implementation | Not supported as a guarantee |

The test commands are in [CONTRIBUTING.md](../CONTRIBUTING.md#build-and-test). The read-only
`dist/WindowHarbor.app/Contents/MacOS/WindowHarbor --diagnose` does not verify restoration.

## Functional gaps

Priorities: **P0** is a risk of losing or wrongly overwriting a profile. **P1** is the
original scenario. **P2** is further convenience.

| Question | Priority | Current state | What counts as a solution |
| --- | --- | --- | --- |
| Native fullscreen Space on its own monitor after a cable event | P1 | Moving the same Space to its target is not implemented as a verified feature. The Engine has an experimental exit, move and re-enter that can run automatically on reconnect. UUID continuity, Split View and focus are not verified | An opt-in experiment that moves a whole Space to another display through Mission Control; proof that identity and Split View are preserved |
| Moving between Spaces / keeping the exact Desktop | P1 | Not implemented for placing or restoring. Reads of the desktop map feed the trace, one menu line, one restore rule and a stored desktop per window; none is verified on real displays, and macOS 26.7.1 is the only version tried. The restore rule only waits: restore never chooses a desktop. The stored desktop (UUID, kind, display, position) is trusted only while the boot time of the Mac matches, and no decision reads it. Desktop UUIDs survived two restarts of the Mac, on 18 and 21 November 2026 (two of two found again each time); these are observations, not a guarantee. See [Space reads](architecture/architectural-design.md#space-reads-inside-the-scan) | An explicit strategy and an honest description of the guarantees that can be reached; do not mix this with ordinary geometry |
| Matching windows after an app or WindowHarbor relaunch | P1 | Binding uses a window's lifetime reference, or else a unique AXIdentifier with a compatible mode and frame. A window with no reference (two windows of one app with identical frames) is bound as a group only if its saved records would restore identically. If the records differ it is still held back: on 2 December 2026 three fullscreen Firefox windows stayed held for more than four hours. When an app's only window is replaced within a minute, as by an update, the new window takes the saved places; apps with several windows, such as Firefox after an update, still lose theirs. Real compatibility is not accepted. Core regression tests exist; there is no manual check. See [matching](architecture/architectural-design.md#3-matching-and-profile-learning) | Verified durable identity, compatibility with real apps, and an explicit manual binding when the safe conditions are not met |
| A display UUID that changes through another dock or port | P1 | Exact UUID only; hardware metadata is saved | Aliases that the user confirms, and a way to tell identical models apart when they have no unique serial number |
| A new environment | P1 | Implemented in code: for an unfamiliar key, `Engine.settle` leaves old profiles alone and learns after the cooldown. Not verified manually | Saved profiles are not overwritten by transitional frames; a new environment is learned after it settles |
| Cable hotplug and macOS restoring things by itself | P0 | A read-only topology log (`--record-topology`) is implemented and covered by tests; not verified manually. The Engine settles the physical topology only. Space-level settling and a full map of Spaces are missing | Two-level settling, physical plus Spaces; a grace period; a minimal plan after macOS restores windows itself |
| Sleep, wake and clamshell as general compatibility | P2 | The reporter says wake works normally | A general regression matrix, without blaming the user for a wake failure |
| Stage Manager, Split View and macOS tiling | P1 | No special support | A defined scope of support and separate tests, without mistaking a temporary animation for the user's intent |
| Minimized, hidden and other-Space windows | P1 | Minimized windows are skipped on capture and restore, and the minimized state is not restored. Placements are not removed on merge. A windowed window on a hidden desktop of another display than the saved one waits, not written, until its desktop is shown; not verified on real displays. Windows on desktops never shown are searched for through a private read-only call: the probe found 6 of 10, and the rest stay unmanaged and are only counted. Tested with fakes only | Do not unminimize or activate apps until the UX is decided; check the waiting rule on real displays; apply deferred restore where it is needed |
| Apps with non-standard AX | P1 | Only `.regular` apps and standard windows | An app compatibility matrix, exceptions, and a clear partial restore |
| Unsupported AX notifications | P1 | Registrations are made without much diagnostics | A rare state check, health counters for subscriptions, and no constant polling |
| Stale closed windows | P2 | Implemented and checked with a stub AX; not verified manually. A record is removed during an ordinary admitted capture once the app has quit, or when it has no lifetime reference, but a row with an AXIdentifier stays until it is 30 days old, counted from its last change (there is no "last seen" field). Rows with an AXIdentifier stay pending for restore until then. Windows of running apps are not removed | Manual acceptance; a "last seen" field. Removing a row as soon as a window closes was rejected, because the system window list can briefly lose a window |
| Source of changes / user intent | P1 | AX does not report the origin of a move or resize. Outside the gate, programmatic moves are learned too | A defined policy and a check for conflicts with other window managers |
| Undo and change history | P1 | A one-step Undo of windowed geometry keeps the affected windows from automatic learning after the cooldown; an explicit Save or a successful Restore lifts the hold. Checked with a stub AX; manual acceptance is missing | Fullscreen and Space Undo, a history longer than one step, undoing learning, and persistent history remain plans |
| Delayed verification | P1 | A check 1 second after a restore is implemented and covered by tests; not verified manually | A delayed check after the animation, cancelled by a new epoch |
| Per-process budgets and backoff | P1 | Only a timeout on each single AX call | A limit on the total time spent on a hung process, and a measure of responsiveness |
| Backup recovery and migrations | P0 | Explicit recovery from the menu after a load failure is implemented, with Core and Engine tests. An error changes neither the main file nor the backup | Manual acceptance of the UI and of compatibility, and of schema migrations; none has been done |
| Toggling AX permission while the app runs | P1 | Trust checks and a 1.5 second readiness timer are implemented: when access is granted, freeze and settle are called, and the first trusted settle skips restore. Observers are not torn down separately when access is revoked. Profile safety and further learning after a regrant are not verified | Safely stop and restart observation without losing the profile |
| Developer ID, notarization and updates | P2 | The manual workflow prepares only an arm64 ad-hoc draft prerelease; Developer ID and notarization wait for enrollment in the Developer Program ([steps](releases.md#deferred-developer-id-and-notarization)). No Intel release. The updater is an experimental Beta; a real A to B update has not been accepted | A signed, notarized build; safe completion of operations and IO; a check of the installation and of AX identity; and an A to B update |

Also open: complete discovery of inaccessible windows and a current map of Spaces. The
runtime uses only live AX. Spaces metadata is unverified; it never confirms a window or
creates an identity. The profile writer lock is advisory: manual edits and older versions
that ignore it are not blocked
([design](architecture/architectural-design.md#5-persistence-undo-and-diagnostics)).

## Mandatory manual scenarios

None of these has been run. On 11 November 2026 the maintainer chose a controlled manual run,
with the results handed over afterwards. The maintainer keeps a step-by-step protocol and a
results template privately.

1. A MacBook alone, then an external display, then alone again, then the same display;
   ordinary and maximized windows of several apps.
2. Two external displays, a different connection order, a monitor on the left or above,
   a change of primary display, opening and closing the lid.
3. A change of scaled resolution, rotation, the Dock on another side, hiding the Dock and
   the menu bar.
4. The user moves a window right after a restore. The new intent must win, without being
   pulled back.
5. A hung app, and a window whose minimum size is larger than the target area. The
   utility's interface stays responsive, and the result is marked partial.
6. Minimized windows, a hidden app, several Spaces and Stage Manager; no unwanted focus
   switching.
7. Revoking and regranting the AX permission, and relaunching WindowHarbor; the saved JSON
   is not lost.
8. A corrupted database, a write that cannot happen, an existing backup; an error does
   not lead to a silent replacement of the database.
9. Native fullscreen and Split View are a separate, controlled study: the current build
   may leave fullscreen and enter it again. Record the actual mode, display, focus, the
   makeup of Split View and the Space identity. Exit, move and re-enter does not count as
   moving the same Space.
10. 20 dock reconnect cycles and an overnight sleep/wake; compare the profile diff and
    the actual frames with the originals.

Across the scenarios, also cover several windows of one app, identical geometry, and
accessibility that arrives late on another Space. Check the saved layout separately from what
is visible.

### Rules for a controlled run

- Use a disposable account or a VM with only test documents and windows. Never run an
  automated restore against a normal session. Build and package checks never launch the app.
- Choose the OS, hardware and apps explicitly. A combination that was not run stays untested;
  it is not inferred from another machine.
- Never fill a scenario with invented results. NOT RUN and UNKNOWN do not count as passed.
  Until real results exist, keep the manual matrix marked unaccepted in the README and the
  release notes.

For every scenario that was run, record:

- The date, commit, OS build, Mac architecture, displays, dock and connection, and app versions.
- The arrangement of the test windows, and the command or event that started the operation.
- The expected result, and the actual geometry, mode, display and focus, with the profile and
  backup unchanged or not.
- Pass, fail, partial or not run, with a minimal reviewed diagnostic excerpt if needed.

## Open questions about fullscreen

The fullscreen research rests on sources gathered on 5 November 2026; they were not
re-checked when the documents were last synchronized. The build environment and the limits
of the checks are recorded in the maintainer's private verification log; its OS version does
not prove that the Space backend works elsewhere. A probe on macOS 26.7.1 read every Space of
every display and the Space of each window, including windows on desktops that are not shown.
Private WindowServer calls stay read-only, as [AGENTS.md](../AGENTS.md) requires.

Each question needs its own experiment:

- What happens to a native fullscreen window when its display disappears?
- Can its target display be learned without private WindowServer APIs?
- Which windows are unavailable from an inactive Space?
- How can the existing exit, move and re-enter be isolated, and is it acceptable as an
  explicit fallback?
- How can order and focus be kept?
- What happens when the user cancels or interferes?

Until there are results, fullscreen restoration remains an unfinished part of the original
task.
