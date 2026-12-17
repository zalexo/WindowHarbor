# WindowHarbor — Architectural Design

> **Canonical Architectural Design.** Reviewed 12 November 2026; includes CI, bounded recording, diagnostic archive privacy,
> narrowed learning holds, saved-row retention, the Saved Setups window and removal of the
> fullscreen-to-maximized conversion preference.
> Update this document and/or [HLD](high-level-design.md) with source changes.
> This describes implemented paths, including known deviations; it is not an acceptance report.
> The maintainer records checks and tested platforms in a verification log kept in a
> private source repository.

## 1. Components and execution contexts

![Components in three lanes: main thread, the serial Engine/AX queue and ProfileWork.queue](diagrams/queues.svg)

*Where each component runs, and the hand-offs between the main thread, the serial Engine/AX queue and ProfileWork.queue.*

| Source | Responsibility and context |
| --- | --- |
| [App.swift](../../Sources/WindowHarbor/App.swift) | Menu/lifecycle, display sampling on main, workspace observers, 1.5 s AX trust refresh, manual commands and CLI dispatch |
| [ApplicationUpdater.swift](../../Sources/WindowHarbor/ApplicationUpdater.swift) | Main-actor lazy manual updater; native Sparkle download/install/relaunch only in opt-in Beta Debug, HTTPS archive policy; termination delegated to AppKit/Engine |
| [AboutPanel.swift](../../Sources/WindowHarbor/AboutPanel.swift) | Main-thread About presentation; bounded columns, wrapping text and content-fitted panel height; no Engine/AX/IO |
| [Displays.swift](../../Sources/WindowHarbor/Displays.swift) | Main-thread NSScreen/CGDisplay snapshot, UUID/hardware metadata, mirroring filtering and AppKit-to-AX point coordinates |
| [Accessibility.swift](../../Sources/WindowHarbor/Accessibility.swift) | AX wrappers and live element registry on the serial AX queue; observer run-loop callbacks enqueue work |
| [SavedSetupsPanel.swift](../../Sources/WindowHarbor/SavedSetupsPanel.swift) | Main-thread Saved Setups window: one grid row per saved display setup; no Engine/AX/IO |
| [SavedSetupSummary.swift](../../Sources/HarborCore/SavedSetupSummary.swift) | Pure presentation summary of a profile database: display labels, row count, newest change; no identities |
| [ProfileFolder.swift](../../Sources/WindowHarbor/ProfileFolder.swift) | Directory creation/chmod on ProfileWork.queue, Result delivery to main for Finder/error UI |
| [ProfileStartup.swift](../../Sources/WindowHarbor/ProfileStartup.swift) | Acquires ownership on ProfileWork.queue; only success dispatches Engine/UI startup to main |
| [ProfileWriterLease.swift](../../Sources/HarborCore/ProfileWriterLease.swift) | Nonblocking lifetime flock on a persistent companion file, canonical parent directory and close-on-exec descriptor |
| [Engine.swift](../../Sources/WindowHarbor/Engine.swift) | Epoch, learning/restore gates, capture, rebinding, geometry/fullscreen attempts, Undo, quarantine and asynchronous persistence coordination |
| [RestoreProgress.swift](../../Sources/WindowHarbor/RestoreProgress.swift) | Queue-confined restore pass with separate geometry applied, fullscreen scheduled/applied/verified/failed and aggregate status |
| [FullscreenVerification.swift](../../Sources/HarborCore/FullscreenVerification.swift) | Pure mode/minimized/frame/destination acceptance; no Space identity claims |
| [FullscreenOperations.swift](../../Sources/WindowHarbor/FullscreenOperations.swift) | Queue-confined operation ownership (UUID, epoch, learning generation) and injectable fullscreen AX boundary |
| [TraceLog.swift](../../Sources/WindowHarbor/TraceLog.swift) | Session-local Space change counter; unified/local trace delivery on ProfileWork.queue |
| [TopologyRecorder.swift](../../Sources/WindowHarbor/TopologyRecorder.swift) | Separate `--record-topology` mode; no Engine/AX; main-only asynchronous display sampling |
| [TopologyRecordingPipeline.swift](../../Sources/WindowHarbor/TopologyRecordingPipeline.swift) | Ordered bounded admission, async main sampling and ProfileWork IO, dedicated journal lease |
| [TopologyLogStore.swift](../../Sources/HarborCore/TopologyLogStore.swift) | Two bounded JSONL generations and capped legacy migration on ProfileWork.queue |
| [Layout.swift](../../Sources/HarborCore/Layout.swift) | Frames, environments, identities, learning, matching, the hold predicate, saved-row retention, LearningGate and OncePerKeyRestore |
| [PassiveSpaceInspector.swift](../../Sources/HarborCore/PassiveSpaceInspector.swift) | Parser of a supplied Spaces dictionary; metadata only, no window identities, learning or restore confirmations |
| [SpaceMetadataObservation.swift](../../Sources/HarborCore/SpaceMetadataObservation.swift) | Read-only, 2 MiB-capped Spaces preference reader; only aggregate counts/errors escape |
| [SpaceMetadataMonitor.swift](../../Sources/WindowHarbor/SpaceMetadataMonitor.swift) | Main-owned request coalescing, IO on ProfileWork.queue, async main UI result; no timer/AX |
| [SpaceMap.swift](../../Sources/HarborCore/SpaceMap.swift) | Pure, `Sendable` typed map of displays and Spaces, its parser (strict outer shape, an "unexpected shape" result), and the difference between two maps; no AppKit, no titles |
| [SpaceSource.swift](../../Sources/WindowHarbor/SpaceSource.swift) | `SpaceSource` protocol, the thin SkyLight adapter (lazy `dlopen`/`dlsym`, injectable lookup, one window per call), the launch check with its crash-guard marker, and the `--diagnose` lines |
| [WindowLifetime.swift](../../Sources/HarborCore/WindowLifetime.swift) | Boot/process/window references, ProcessLaunch (PID with launch date), stable one-to-one correlation and registry UUID recovery; pure logic |
| [SystemWindowMetadata.swift](../../Sources/WindowHarbor/SystemWindowMetadata.swift) | Public numeric CG window snapshots (correlatable records, every listed window number and its owner process) and boot scope on the serial observation queue; no file IO, names or images |
| [ProfileStore.swift](../../Sources/HarborCore/ProfileStore.swift) | Schema-1 load, permissions, backup/save and explicit recovery on ProfileWork.queue |
| [RestoreVerification.swift](../../Sources/HarborCore/RestoreVerification.swift) | Pure delayed geometry-verification decision; Engine schedules/reads AX separately |
| [RestoreUndoBuffer.swift](../../Sources/HarborCore/RestoreUndoBuffer.swift) | One in-memory geometry snapshot scoped by environment and epoch |
| [WindowSpaceTracker.swift](../../Sources/HarborCore/WindowSpaceTracker.swift) | Diffs observations into window transitions. A known Space reading replaces the guess from absence and adds `movedSpace`; with no reading it behaves as before. It obtains nothing itself |
| [SpaceReading.swift](../../Sources/HarborCore/SpaceReading.swift) | Pure: joins a window's Space ids with the map (shown, hidden, unknown, and the evidence a profile may keep), the rule that accepts a window number (direct, correlated, mismatch), the trace summary and counts, and the menu line text |
| [HiddenWindowDiscovery.swift](../../Sources/HarborCore/HiddenWindowDiscovery.swift) | Pure: the bounded search over element ids (`HiddenWindowSearch`, generic over the element type), the per-launch resume cursors (`HiddenWindowTargeting`), the limits and the trace summary |
| [HiddenWindowProbe.swift](../../Sources/WindowHarbor/HiddenWindowProbe.swift) | Thin adapter: `_AXUIElementCreateWithRemoteToken` looked up at run time (missing symbol means off); reads role, subrole and window number only |
| [SpaceRestorePolicy.swift](../../Sources/HarborCore/SpaceRestorePolicy.swift) | Pure: the single restore rule that uses Spaces (`mayRestoreNow`) and the plain-English waiting line; used by the restore loop and by the pending-window test in `capture` |
| [BootTime.swift](../../Sources/WindowHarbor/BootTime.swift) | Reads `kern.boottime`; stamps stored desktops so that their UUIDs are trusted only until the next restart of the Mac |
| [DiagnosticArchive.swift](../../Sources/HarborCore/DiagnosticArchive.swift) | Bounded local trace, metadata and ZIP creation; no system logging-profile detector |
| [TraceEvent.swift](../../Sources/HarborCore/TraceEvent.swift), [TopologyEvent.swift](../../Sources/HarborCore/TopologyEvent.swift) | Log/event formats; include identifiers, not window/document contents |

`Engine.queue` (`app.windowharbor.accessibility`) is serial; AX IPC uses a 0.25 s
messaging timeout. `ProfileWork.queue` (`app.windowharbor.profile`) serializes profile
IO, backups, logs, archives, profile-folder preparation and passive Spaces metadata reads. AppKit screen snapshots
belong to main. Both menu/About folder actions use ProfileFolder.prepareForOpening:
createDirectory and setAttributes execute on the existing profile queue, followed by
an asynchronous main callback for NSWorkspace.open or the error alert. The callback
weakly references AppDelegate so teardown does not present late UI. No profile/backup
bytes are touched, no AX IPC or extra queue/poll loop is added. The path is a fixed
local directory, not a topology-dependent observation requiring an epoch.

Engine no longer reads Spaces preferences; the old logging-profile detector is absent.
These close the identified normal-app file IO paths on the main and AX queues. Recorder
writes now also run asynchronously on ProfileWork.queue.
System UI internals and total filesystem latency are not measured; a timeout per AX
message is still not a per-process scan budget or measured response guarantee.

About presentation is built separately by AboutPanel.make. The promotional website row,
button and AppDelegate URL-opening action have been removed; the profile-folder action
remains. This UI removal is independent of the future manual updater/feed plan.
Every section has the same
bounded body width; info keys use the measured longest caption, values have an explicit
remaining width and wrap. The panel height follows the stack fitting size, with ordinary
title-bar content geometry. Long status text cannot expand an unconstrained grid beyond
the window or push captions out of its left edge. Existing About actions/metadata remain
in AppDelegate; constructing the view starts no Engine, observation or file IO. AppKit
layout tests and an offscreen render use synthetic metadata, not the running user's app.

Completed scan counts have an independent main-thread callback, onWindowCountChanged,
shared by capture, restore and Undo scans on the existing serial AX queue. The count is
unique registry identities returned by that observation, not save updates or complete
Space coverage. No extra AX scan or polling is requested by the menu/About. Passive metadata IO is separate, as described below.
AppDelegate retains the last count independently of status text, shows the simple Windows count in normal operation,
distinguishes unknown from observed zero, adds (paused) only when paused and hides counts when AX
permission is absent. Permission changes reset the cached count until the next scan.
An open About panel refreshes status/count/trust fields and refits height on main.
A matching warning reports unresolved candidate count while the observation count stays
visible. Save completion no longer labels its update count as monitored windows.
Normal unchanged captures clear an obsolete matching notice when no protection remains.
The count itself does not authorize matching/restore; seeing a window is not a confirmed
binding to a previously saved window.

Saved Setups replaces the former Spaces data menu line. Engine publishes
`SavedSetupSummary.summaries(from:)` through onSavedSetupsChanged on main whenever its
applied database changes: after load, backup recovery and each successful save. A summary
holds the environment key, display labels (the stored name, or the size in points when
the system gave none), the number of saved rows and their newest change. AppDelegate
keeps the latest list; nil until the first load, so a failed load leaves the item
disabled instead of showing zero. The item reads "Saved Setups (N)…" and opens
SavedSetupsPanel: a headline saying whether the connected displays are saved, a grid with
a check mark on the row whose key equals the current NSScreen environment key, greyed
rows for setups without saved windows, and a note. An open window is rebuilt only when
the list or the current key changes, keeping its top-left corner. Building or refreshing
it performs no AX call, scan, timer or file IO, and it exposes no window identity,
AXIdentifier, frame or title. A row count is what is stored, not a promise that those
windows can be matched or restored. Deleting a setup from this window is not implemented.

The matching notice offers Save Current Positions directly below it in the menu and
About. The existing menu action is moved, not duplicated. About updates the button's
visibility/enabled state and refits height with the notice. The shared presentation
predicate recognizes the Engine matching-status wording; it does not authorize learning.
Both actions call the existing manual Save handler, available with Accessibility trust
and outside profile recovery. Rendering or refreshing the notice never invokes Save.
Engine transition/cooldown/relocation and successful-persistence checks still govern the
request. Accepting readable current positions does not prove relaunch identity or delete
unseen saved placements.

## 2. Environment, observation and data

`Environment.key` sorts exact display IDs and includes rounded frame x/y/width/height
in points. VisibleFrame, rotation, scale and primary ID are not independent key fields;
geometry changes may indirectly change the key. Hardware metadata is retained for
possible future aliases, not used to merge monitors automatically. Largest frame
intersection selects a display. Normalized geometry is relative to visibleFrame;
maximized restores to the current visibleFrame, floating is clamped on restoration.

The registry assigns live UUIDs using process launch identity and CFEqual AX elements.
It scans `.regular` apps, subscribes to creation/focus/move/resize/minimize/destroy and
retains cached elements across Space changes when they remain readable. Termination
and destroy remove live entries. Missing windows do not delete profile rows by merge.
Cached readability does not prove that a window is on an active Space; subscription
errors and process backoff are not fully diagnosed.

The Spaces parser accepts an explicitly supplied dictionary for observation/research.
It preserves individual tile metadata without manufacturing WindowIdentity UUIDs.
parseMetadata returns PassiveSpaceParseResult: unsupportedSchema or unverifiedMetadata
with tiles and an incomplete-entry count. Recognized empty metadata is not a verified
empty inventory; no freshness/coverage/live identity claim is available in either state.
The caller's PID-to-bundle mapping and tentative display association remain unverified.
Engine neither reads the preferences file nor uses metadata to update profiles,
clear quarantine or mark pending windows handled. A tile/Space/PID/window ID is not
a live AX identity. This keeps unseen metadata out of learning/restore;
it does not claim a complete or fresh Space inventory.

AppDelegate requests passive observation through SpaceMetadataMonitor when About opens
and after each completed AX scan while About is visible; the menu no longer shows it. There is no new timer or AX call. Main owns one
in-flight request and one latest pending request; superseded results are suppressed.
ProfileWork.queue invokes SpaceMetadataObservation.read against
~/Library/Preferences/com.apple.spaces.plist, using 64 KiB chunks with a 2 MiB input cap.
Only fullscreen tile count, monitor-record count and incomplete-entry count reach UI.
The reader supplies no PID-to-bundle mapping and does not inspect title fields. Missing,
unreadable, invalid plist, unsupported schema and oversized input remain distinct from
recognized empty metadata. A monitor record without Spaces contributes an incomplete
entry instead of discarding other monitors; an explicitly wrong Spaces type is unsupported.
Completion is async on main and cannot trigger another read.
Menu and About label the observation count Windows; About shows Spaces data separately.
The latest AX observation remains its source; a tooltip explains limited availability. Display records can include
disconnected displays; physical active displays still use NSScreen. Counts can overlap
AX or be stale and are never summed or persisted as identities/profiles/restore evidence.
This restores the useful read-only part of the earlier reader, without its bundle-level
exclusion or unsafe fabricated profile identities.

### Space source at launch

Engine takes an optional
`SpaceSource` (the app passes the SkyLight one; tests and the default pass none).

1. If the hidden switch `SpaceReadsDisabled` (a `UserDefaults` bool, read at launch) is set,
   nothing is called and the state is `disabled`.
2. On Engine's serial queue the symbols are looked up. A missing one gives `missingSymbols`.
3. On `ProfileWork.queue` a marker file in the Application Support folder is checked. A marker
   written by this build on this macOS version means an earlier launch did not finish its
   read: the state is `guardTripped` and nothing is read. A marker from another build or
   macOS version is stale and is overwritten, so an update of WindowHarbor tries again.
4. Otherwise the marker is written, and only after that write the one map read runs on
   Engine's queue. The marker is cleared after the read returns. A failed marker write
   means no read.
5. The result is `ready` (with the parsed map), `unexpectedShape` (the outer shape was
   wrong) or one of the states above. The launch trace has one `phase=spaceSource` line.

When reading is off because of the guard or a wrong shape, the status menu says that reading
desktops does not work correctly on this macOS version and that WindowHarbor needs an
update. For missing symbols it says desktops are unavailable on this macOS; for the hidden
switch it says reading is turned off. `--diagnose` runs the same check on its own queue and
prints the state and the parsed map (display id prefixes, Space ids, kinds, current Space).
No new timer, queue, file watcher or notification subscription is added, and no call
changes a window or a Space.

### Space reads inside the scan

The restore rule and the stored desktop evidence are described in their own sections below.
Without a source, or with one that is not `ready`, no
capture, restore, learning, pruning or saved byte depends on a Space reading. With one, the
readings feed the trace, the window tracker, one menu line, the restore rule and the stored
evidence below.

When Engine has a source and its launch state is `ready`, `observeWindowSpaces` makes one
bracketed read after the Accessibility reads of a scan, on Engine's serial queue, never on
the main thread: the display map, one `spaces(ofWindow:)` call for each window number (at
most 256 distinct numbers), and the display map again. A merged multi-window call cannot say
which window is where, so each number is asked about alone. If the two maps differ the
snapshot is `unstable`: it is traced and used for nothing else. If a call fails or the cap
is reached it is `partial` and the windows without an answer read `unknown`. A scan that is
skipped before it scans reads nothing. At `settle` Engine reads the map alone, for the
trace, so a cable event leaves a record of where the desktops were.

Window numbers come from `AccessibilityRegistry`, and only after the launch check said
`ready`: `_AXUIElementGetWindow` is looked up at run time (a missing symbol means
"unlinked"), and its answer is accepted only if the same scan's listing holds that number
for the same process. The existing frame correlation is the second source. If both exist and
differ the window gets no number and the scan counts one mismatch. The number is cached
beside the element in memory and checked against every scan's listing. A group of windows
that share a frame has a reading only when every member is on the same single Space. The
number itself never becomes part of `WindowIdentity`, but when frame correlation gave a window
no lifetime reference, a linked number gives it an exact one
(`WindowLifetimeReference.direct`: boot session, process, launch date, number). A window found
by discovery gets that reference when it joins the registry. So a window on a desktop never
shown is matched to its saved row at the first save after launch, not a scan later.
A twin gets no such reference: when another listed window of the same process has the same
frame (IntelliJ IDEA keeps two at one fullscreen frame), either number may come back from one
launch to the next (`SystemWindowRecord.isSingle`).

`WindowSpaceResolution` turns a window's Space ids and the map into `shown`, `hidden` or
`unknown`. `WindowSpaceTracker` uses a known reading instead of guessing from absence and
reports `movedSpace`; an `unknown` reading leaves today's transitions untouched.

Trace lines, in category `space`: a `phase=read` line per scan (counts of linked, unlinked,
mismatched, shown, hidden and unknown windows, `unregisteredHidden`, `spaceReadMs`, and the
read state), `phase=map` for each display whose line changed, and `phase=spaceMoved` with
`steady=true` when the displays stayed as they were between the two reads. Every
summary line carries `spaceId` (the current Space of each display) and `spaceState` when
there is data, and keeps the exact old text `spaceId=unavailable` when there is none.
`unregisteredHidden` counts windows of regular applications that the system lists on a
hidden desktop and no registered element is linked to (most of them are found
and counted as `hidden` instead).

The menu shows "n windows on other desktops" next to the window count when reads are ready
and the count is above zero. It counts windows read as hidden plus `unregisteredHidden`.
Nothing is shown when reads are unavailable, because the notice above already says so.

### Windows on desktops never shown

Public Accessibility returns no window of a desktop
that was never shown. When the launch check says `ready`, the switch `HiddenWindowDiscoveryDisabled`
is not set and the private symbol exists, `Engine.scanWindows` follows `registry.scan` with
`discoverHiddenWindows`, on the same serial queue and never on the main thread. It takes
`WindowLinkSummary.unlinkedOwners` (listed windows no element is linked to, with their process),
asks the Space source which of them are on a hidden desktop (one map read, one call per number, at
most 256), and passes that set, by process, to `AccessibilityRegistry.discoverHiddenWindows`.

The search is cut into slices, one in each ordinary scan. The registry keeps a `HiddenWindowTargeting`
with one resume cursor per process launch: the next element id and the wanted numbers the cursor was
started for. `HiddenWindowSearch.run` starts at the cursor and keeps an element only if its role is a
window, its window number is wanted and its subrole is the standard window (read in that order, so the
subrole is read only for a wanted window). It stops when all wanted numbers are found, at id 3999,
after 60 ms for the process, or when the scan's 120 ms are used; the cursor then keeps the next id and
a later scan continues from it. Processes with the least progress go first. A cursor is dropped when
the process exits or is relaunched or when none of its numbers is wanted any more; a new wanted number
restarts the process from id 0; a finished search rests until the first scan after a settle
(`hiddenDiscoveryForce`), which searches again from id 0. No timer, queue or polling loop is added. Found elements are registered through `adoptDiscovered`: new identity, the same
observers, the origin `discovered(number)`, the number linked. The engine appends them to the scan's
result, so the bracketed read, tracking, learning and restore see them in the same scan.

Deduplication is in `registerPublic`: an element returned by public Accessibility is the same window
when the registry already holds an equal element (`CFEqual`) or a discovered window with the same
number; the identity is kept and the origin becomes `listed`. A scan forgets a discovered window
whose number has left the listing or now belongs to another process. Trace: `phase=discover`
(counts, milliseconds, whether a limit was hit, and `unfinished`, the processes with ids left to try), `phase=windowDiscovery` at launch, and
`discovered=n` on the `phase=read` line when above zero. The menu count includes such windows as
`hidden`. Nothing here writes a frame; the waiting rule of the next section still decides when a
found window may be written.

### Restore waits for a hidden desktop of another display

`observeWindowSpaces` gives each tracked
observation `SpaceRestoreFacts` (read stable, mode, visibility, kind and display of the one
Space the window is on). They are present only for a `stable` read and a window with a known
reading. `SpaceRestorePolicy.mayRestoreNow` answers "wait" only when the read is stable, the
mode is one desktop set per display, the window is hidden on exactly one ordinary desktop whose
display is known and differs from the saved display, and the window is not fullscreen. Every
other input answers "restore as today".

The same predicate is used in two places: the `restore` loop, after a row is matched and before
any frame is written, and the `hasLivePendingWindow` test in `capture`. A deferred window is not
marked handled and stays pending, so automatic learning skips its row; `capture` hands its
tracked observations to `restore`, so nothing is scanned or read twice. If only the loop used
the predicate, capture would start a restore every 5.2 s and keep the learning gate closed.
`RestoreProgress.deferred` is counted and appended to the status text ("2 windows wait for
their desktops"), which is also what a manual Restore ends with. The restore result trace line
gains `deferred=n` above zero; each deferred window writes one `phase=deferred` line with
display id prefixes only. When the desktop is shown, the active-Space notification leads to a
capture, which restores the window as it restores any reachable pending window.

### Stored desktop evidence

`Placement.space` (`SpaceEvidence`: UUID, kind,
display, 1-based position among desktops) and `Profile.spaces` (`SpaceLayout`: desktops of each
display and `kern.boottime`) are optional and are not encoded when nil, so with no source the
file is byte for byte what it was; `schemaVersion` stays 1 and older profiles load. They are
written only inside the capture's admitted learning write, from the same bracketed read, and
never from an `unstable` one. An unknown reading keeps the stored evidence. `ManagedSpaceID`,
window numbers and titles are never stored. Stored UUIDs are trusted only while the boot time
matches within 60 s (`SpaceLayout.isTrusted`). When the boot time changed, the write replaces
the layout, drops the evidence it could not refresh and traces `phase=bootChanged`. A change of
the evidence alone is one update and one save. Nothing reads the stored evidence to decide
anything.

## 3. Matching and profile learning

`WindowMatcher.match` is exact bundle/session matching. `deduplicatePlacements` only
collapses repeated rows for that same registry UUID and bundle, keeping the newer
record. It preserves different windows with identical geometry, mode, display or
AXIdentifier. The old dead-geometry and shadow-duplicate pruning are removed.

`rebindPlacements` first tries a unique WindowLifetimeReference for the same bundle.
It contains boot UUID, owner PID, owner launch date and CGWindowID together; no field
alone is durable identity. A matching reference can recover the same existing window
even if geometry/mode changed during topology transitions. Duplicate saved/candidate
references, already claimed live UUIDs and invalid references are rejected.

AccessibilityRegistry obtains two public CGWindowListCopyWindowInfo snapshots bracketing
AX frame reads inside the existing serial scan. SystemWindowMetadata projects layer-zero
records to PID/number/bounds only; names/titles are not extracted. Zero-area surfaces are
excluded; malformed metadata rejects the snapshot. A CG record must keep identical PID,
ID and bounds across both snapshots. AX/CG frames must agree within 1 point, and matching
must be unique in both directions and both snapshots. Missing boot/launch/frame/snapshot,
movement or ambiguity yields no new reference. This is conservative correlation, not a
platform promise of complete discovery. Boot UUID uses read-only kern.bootsessionuuid;
unavailability disables this path. No extra AX queue, main scan, file IO or polling loop.

Existing CFEqual elements retain their registry UUID. On destroy, up to 256 retired
identities (without AX handles) remain in memory until process termination or reuse.
A freshly correlated replacement recovers its old UUID only for a unique prior/observed
reference and if the old UUID is not currently observed; this retains per-window learning
holds and cross-environment profile identity through AX element replacement. New references
are persisted only by the existing capture/save path, with all admission checks intact.
WindowIdentity.lifetime is optional in schema 1, so old profiles/backups still decode.
Unknown legacy rows are not guessed: without a reference or meaningful identifier they
match nothing, so ordinary admitted capture learns the readable windows as new rows with
references and the retention rule below removes the old rows. Target-application
relaunch, reboot and recreated CG windows end a reference; identical frames
leave a window without one. `WindowLifetimeCorrelation.cohorts` still recognises such
windows as a group: N elements of one process with a known launch whose frame matches the
same N stable system records in both snapshots, with no other element or record matching
any of them. A group states which system windows its members are together, never which
member is which; `AccessibilityRegistry` keeps the groups of the latest scan and
`WindowRegistry.systemWindowCohorts` exposes them. A group whose saved rows differ can
still require the conservative hold or a manual Save.
Trace phase=windowMatching records only candidate/reference/rebound/unresolved counts,
the number rebound as members of a group (interchangeable) and the number of candidates in
groups (grouped), including unresolved without a reference or meaningful AXIdentifier; no raw reference,
title, frame or AXIdentifier values are logged. This does not confirm restore success.

The fallback heuristic attempts a binding only when all signals agree:

1. Same bundle; an unclaimed candidate with a non-empty, non-generic AXIdentifier
   unique across all saved rows and live candidates of that bundle, including claimed rows.
2. Known compatible mode: fullscreen to fullscreen, windowed to floating/maximized;
   unknown values never pass this guard.
3. Both normalized frames valid and equal within 0.02 for x/y/width/height. This is a
   conservative matching tolerance, not a measured identity confidence guarantee.

There is no best-score/recency/order or geometry-only fallback. Unmatched saved rows
remain intact in the matcher. The result explicitly identifies unresolved live candidates,
which Engine withholds from automatic learning. `WindowMatcher.couldStillRebind` decides
this per saved row and candidate of the same bundle, mirroring the two paths above; a
candidate is withheld only while one of them could still bind that row to it:

- lifetime: both references are valid and equal but were ambiguous in this pass; or the
  candidate has no valid reference yet, its process launch equals the row's (an unknown
  launch counts as equal), and the row's window number is not absent from the system
  listing of the same observation (an unavailable listing counts as present);
- identifier: the same meaningful AXIdentifier, exactly one saved row of the bundle
  carries it, and the candidate's reading does not already disagree with that row: the
  identifier path binds only a compatible mode and a frame within 2%, so a candidate whose
  known mode differs, or whose frame is read and lies outside that tolerance, cannot be
  bound now and is not withheld. An unread mode or frame may still agree and keeps the hold.
  Earlier versions of the hold ignored mode and frame: a window standing away from its old row was
  neither bound nor learned for the thirty days the row is kept, so it was never restored.

Before candidates are withheld, a third pass binds interchangeable rows. It applies only when every
member of a group is an unclaimed candidate without its own reference, the unresolved
rows of the same bundle and process launch are exactly as many and their references name
exactly the group's windows, no other row names one of those windows, and all these rows
restore identically: same display and mode, and for floating/maximized exactly the same
normalized frame, with no tolerance (restore ignores the stored frame of a native
fullscreen row, so it is not compared). Every pairing then yields the same layout, and rows are
bound in window-number order. This asserts nothing about an individual window: the bound
row takes the live identity, which has no reference; the saved reference is deliberately
not carried over, because it may be the neighbour's window number and would later bind
the row to the wrong window. Such rows are therefore removed and relearned after the
next WindowHarbor restart. Any difference or gap leaves the group withheld as before.

![How a live window is bound to a saved row, step by step](diagrams/matching.svg)

*How a live window is bound to a saved row. Geometry, order or recency never bind on their own.*

A row of a closed window, of an earlier launch of the application, or a legacy row with
neither reference nor meaningful identifier can never be that candidate and does not
block it: the window is learned as its own row. The earlier rule withheld every unclaimed
window of a bundle that had any unresolved row, which became permanent because rows were
never removed. The listing is the union of every window number, of any layer or size,
in the two existing `CGWindowListCopyWindowInfo` calls bracketing the AX scan;
`WindowRegistry.systemWindowIDs` exposes it and only absence is used. No AX call, queue,
timer or file IO was added. Rebinding is deferred while a profile save acknowledgement is in
flight; candidates not already in its snapshot are withheld until an ordinary later
capture. The acknowledgement replaces the database with the snapshot that was sent, so live
IDs rewritten in the meantime would be lost. New topology epochs invalidate candidate
collection before mutation.

`WindowMatcher.pruneUnrecoverablePlacements` is the retention rule, a pure function.
A row is kept while its registry UUID is alive; or its lifetime reference is valid and a
running process launch matches it (PID equal, launch date within 1 s, applications of any
activation policy, plus the launches of windows read by this scan); or it has a meaningful
AXIdentifier and changed no more than 30 days ago (`identifierRetention`, counted from
`updatedAt`), unless the row of a live window of the same bundle already carries that
identifier: the identifier path needs a unique identifier, so the older row can no longer
be bound. Every other row is removed. Geometry, mode and display are not consulted.
Engine applies it in `capture`, after merging updates and after the second admission
check, so it shares the learning gate: no transition, cooldown or relocation, AX trusted,
profile loaded. Only the active environment's profile is touched; an empty process list
removes nothing. Removed identities also leave that environment's quarantine, Undo hold
and pending-restore sets, so a deleted row cannot keep a restore pass pending. The result
is written by the ordinary save with its single backup generation. Trace
phase=placementsPruned carries removed/remaining counts only. Rows of windows that are
still alive in an unvisited Space, or behind an application that does not answer AX, keep
a running process launch and are not removed; rows without a reference never had a way
back.

Automatic learning also skips pending/quarantined/Undo-held/minimized/unreadable windows.
Missing AXFullScreen preserves a saved mode; a new unknown reading remains unknown.
Fullscreen observations on another display do not automatically replace a saved target,
with one exception: `FullscreenMoveEvidence` marks a window as moved when, after an
admitted reading on one display, two consecutive admitted automatic readings of the same
scope show it fullscreen on one other display. A single deviating reading is only a
candidate and is dropped when the next reading disagrees. A scope is
one environment key, transition epoch and learning-gate generation, so the first reading
after a display change, restore pass or fullscreen relocation is never a move, and a
window absent from the admitted automatic readings loses its baseline. Manual Save does
not confirm a move; the displays it accepts become the baselines. An ordinary (not
fullscreen) reading is a baseline too: macOS never makes a window fullscreen by itself,
so a window read ordinary on one display and then fullscreen on another, twice, inside
one scope was made fullscreen there by the user, and the saved ordinary row takes the
fullscreen display. The mark lasts while
the window stays on that display. A replaced fullscreen display is traced as
phase=learnedDisplay. The evidence is memory-only; the profile schema is unchanged. It
cannot tell a late system rearrangement on unchanged displays from a user action.

Two more rules keep a window from being pulled back long after the user placed it.
`OncePerKeyRestore` records when each settle began. A pending saved entry that rebinding binds
to its live window more than `lateBindLimit` (30 s) later is marked handled instead of staying
pending, and `rebindSessionIDs` returns its new live ID: the window had stood unmatched where it
is while the user worked. The Engine traces `phase=keptAfterLateMatch`, keeps the ID in
`lateBoundWindows` (cleared at every topology break) and adds the next admitted reading of that
window to `movedWhileStable`, so even a fullscreen window on another display is learned where it
stands (`phase=learnedDisplayAfterLateMatch`). A binding inside the limit stays pending and is
restored as before. Quarantined windows are read in automatic capture too, but only as evidence:
their readings feed `FullscreenMoveEvidence`, the steady Space moves and
`FullscreenToggleEvidence`, which reports a window read fullscreen in one reading and not in the
next within one scope. A quarantined window that the user moved or turned fullscreen on or off
leaves quarantine (`phase=releasedAfterUserChange`) and is learned where it stands
(`phase=learnedDisplayAfterUserChange` for a fullscreen display). The scope is the same, so
WindowHarbor's own relocation, a restore pass or a display change starts from a baseline.

`WindowSuccession` (HarborCore) gives the saved place of an application's only window to the
window that replaces it, as an update or a restart of the application does. It reads the
window tracker's `closed` and `appeared` transitions of each scan and the windows still tracked per
bundle identifier: an application whose only window closed, and which within 60 s shows exactly
one new window, has replaced it. Two windows closing, a second window, or any window of the
application seen again cancel it. A window that existed before the closure is not new, even when
it is first read after it: the Engine also passes the minimized windows of the scan, which
the tracker does not hold until they are readable, and the system window numbers of the scan's
listing; a new window whose number was listed while the closed one was still there, and is not the
closed window's own number, is not a replacement. Titles are never read. `observeWindowSpaces` hands each
replacement to `applyWindowSuccessions`, which renames the old window's rows in every display
setup to the new identity (where the new window already has a row, the old one is dropped), moves
pending restore state, quarantine, Undo holds and late bindings with them, as a rebind does, traces `phase=windowReplaced` with short sessions and a row
count, and marks the database for the next admitted save. It waits while a snapshot is being
saved, as rebinding does. A replacement whose new window carries the same valid lifetime reference
as the old row is the same system window under a new ID and is left to rebinding. A restore pass
whose own scan renames rows retargets its pending IDs to the new ones. Nothing is moved when a
replacement is noticed; the next restore pass uses the rows.

A window whose frame could not be set writes `phase=failedGeometry` with its bundle
identifier and short session; one that the delayed check finds elsewhere writes
`phase=driftedAfterRestore`. Before, only the counts `failed=` and `drifted=` were traced.

Restore This Setup Now traces `phase=manualRestore outcome=requested` when the command reaches the
Engine, and `outcome=refused` with `reason=displaysChanging`, `otherDisplays` or
`restoreInProgress` when it cannot run; the status line then says to wait. A run that starts
writes the usual restore lines.

A second source of the same evidence comes from the Space map (`SteadySpaceMoves`).
Every map read, at settle and inside each scan, is taken with the display event counter
just before and just after it; App bumps the counter on every display reconfiguration,
sleep and wake before anything else reacts. When two map reads in a row were both quiet,
nothing happened between them, and they list the same displays, a fullscreen Space with a
UUID that changed display is recorded as moved there by the user. Automatic learning then
treats a fullscreen reading as moved when its Space has such a record for the display the
window is on, and the window's frame and its Space agree on that display. Accessibility is
not needed for the map, so a move made before the first window reading of a scope (for
example while the app waited for the permission) is still learned; the first-reading rule
above would miss it. Records are keyed by Space UUID and dropped when the Space leaves the
map; a fullscreen Space gets a new UUID on each fullscreen entry. Such a learning is traced
as phase=learnedDisplayFromSpaceMove.

What stands on screen when WindowHarbor starts is the layout (`LaunchLayout`). At the
first trusted settle of a launch Engine notes the display event count. Until it changes,
the first admitted automatic reading of each fullscreen window is taken as it stands,
display included, whatever the profile held: a move made while the app was not running,
by the user or by macOS during a cable change, is kept. A reading whose Space is known must
agree with the window's frame on the display. After that first reading, or after any
display event, the rules above apply. Such a learning is traced as
phase=learnedDisplayAtLaunch. The initial settle does not restore, so nothing is moved at
launch.
Manual Save may explicitly accept readable current positions only after capture
admission allows learning. Once admitted it applies none of the per-window filters:
withheld, quarantined, Undo-held and pending windows are all recorded if readable. It
does not resolve missing identity through guessing or confirm unseen windows; manual
linking UI is still future work.

## 4. Transition and restore coordination

Display callbacks advance the locked epoch immediately, then queue freeze. The main
sampler uses three equal usable keys at 1 s intervals; its retry count is bounded.
`DisplaySettleSampler` (HarborCore) holds that rule: a restart or a cancellation supersedes the
readings of an older run. App.swift keeps only the timer and the display reading.
Freeze invalidates pending work and Undo. The first trusted settle does not restore;
new environments start learning after cooldown. Later known environments seed
OncePerKeyRestore.pendingSessionIDs for floating/maximized/nativeFullScreen placements.

Restore uses accessible/cached live matches only. Metadata alone cannot mark an
entry handled. Minimized windows are skipped
and marked handled. Ordinary writes use up to two size → position → size attempts
with immediate readback (4 pt tolerance); failure quarantines the window. A delayed
1 s frame check covers eligible windowed candidates. Cooldown is 5 s; follow-up
capture is commonly scheduled at 5.2 s. These are configured delays, not measured
animation durations. Every Engine delay goes through a scheduler passed to its initializer:
`scheduleFullscreen` for the steps of a fullscreen operation, `scheduleWork` for the rest (the
follow-up capture, the debounce and the delayed frame check). The app uses the Engine queue's
own timer; tests pass virtual time. `LearningGate.capturePermission` distinguishes blocked, observe-only
pending restore and learning. Manual Save cannot bypass transition/cooldown/relocation.
Permission/epoch are rechecked before merge/save. Manual confirmation only clears
pending/quarantine for actual update IDs after successful storage (or a verified
no-op), in the same environment and epoch. A stale save acknowledgement cannot
confirm windows in a newer transition. Pause stops automatic work, not every manual
command: Restore This Setup Now runs in full while paused, fullscreen entry included. A pause that
lands on a settle under way makes it stale; when nothing but the pause ended its epoch
(`Epoch.currentIfOnlyPaused`), the settle is finished as a paused one, without a restore, so the
gate reopens and the setup is current. Resuming forgets
that pause, because it freezes and settles anew. A pause also finishes the gate of the fullscreen
operations it cancels; while any are active the latest gate generation is theirs, since a freeze
cancels them before it begins its own. Either way manual Save, Restore and Quit are available once the cooldown allows.
Outside the gate, a move made by the user is not told apart from a move made
by another application. A Space change or the activation of any other
application schedules an ordinary capture at 0.35 s, replacing a pending one, without
the old active focus sweep. Capture can run the pending restore in cooldown when no
transition is active; that pass does not learn, begins and finishes its own gate
generation, and therefore starts another 5 s cooldown with a follow-up capture at 5.2 s.
The 20 s reconcile and every registry notification request the same capture with the
0.6 s debounce.

![The learning gate decision and the per-window checks of one capture](diagrams/capture-admission.svg)

*One capture: the learning gate first, then the checks for each window. Manual Save passes the same gate.*

![Timeline of a restore pass, the delayed check, the cooldown and the follow-up capture](diagrams/restore-timeline.svg)

*After a known setup settles, and after a Space change or the activation of another application.*

Fullscreen relocation requests exit using `AXFullScreen=false` with button fallback,
checks exit at 0.25 s intervals up to ten times (button retry at attempt five), then
moves to target visibleFrame with up to two attempts and requests re-entry after 0.3 s,
followed by up to four readbacks 1.2 s apart (`FullscreenVerification.entryReadbacks`).
A readback that finds the window known-windowed, unminimized and readable repeats the
`AXFullScreen=true` request, after one frame write back to the target display if the
window left it, and is traced as phase=repeatedFullscreenRequest; the last readback only
decides. The fullscreen button is not pressed for entry. The cause of dropped entry
requests is not measured.
The alternative destination that left
the window maximized, selected by a stored preference, was removed with its menu item;
an old stored value of that preference is ignored. This branch is
reachable automatically; it is experimental, not an opt-in-only research adapter.
The string attribute and preference format are undocumented dependencies despite
public AX transport. No private WindowServer function is called by this path.

![The steps of one experimental fullscreen relocation and how each can fail](diagrams/fullscreen-operation.svg)

*One experimental fullscreen relocation. Every delayed step first checks the operation ID and the epoch. It does not keep the same Space.*

Each fullscreen workflow now owns a unique operation UUID, epoch and learning
generation. Every delayed poll, re-entry and completion first checks that ownership;
callbacks of cancelled or completed operations return without AX IPC or changing
shared state. Repeated completion is ignored. Freeze and pause invalidate the epoch immediately and cancel registered operations on the
serial AX queue. The cross-thread relocation flag carries its epoch, so an old
operation cannot make the new epoch look busy. Completion removes only its own
operation, and only the last active owner may finish the latest shared learning
generation and start cooldown. Follow-up capture also checks its epoch/generation.
Stub AX and virtual-time Engine tests cover cancellation, replay and capture blocking;
operation ownership tests cover both completion orders. This resolves *Fullscreen completion
isolation*.

Final readback requires Accessibility trust, a known unminimized state, a valid frame
and a known expected fullscreen value. The target display must have a strictly greater
positive intersection with the frame than every other display; ties are rejected
without enumeration-order identity. Maximized also requires visibleFrame agreement
within 4 pt. For Maximize this is one bounded read on the existing serial queue, with no
polling loop or corrective write. Fullscreen entry uses the bounded series above; within
it an unknown, minimized or wrong-display reading still terminates at once, and only a
known-windowed reading before the last readback leads to a repeated request. An
unverified result terminates as unverified/failed.

Fullscreen windows are protected from learning before movement and throughout the
operation. Request acceptance records an applied phase, not success. Only a verified
readback clears quarantine and marks success. Terminal failure is marked handled to
avoid an automatic retry loop, but retains quarantine for ordinary capture until the user
moves the window or turns fullscreen on or off; explicit Restore may retry and
explicit Save may confirm readable positions after admission.
Maximize also keeps element-local protection when an element is not yet registered;
the next live scan transfers it to that registry UUID's environment quarantine. This
uses a live handle, not a persisted or durable element identity. Destroy removes the
unregistered handle. Successful Maximize readback permits the delayed manual capture;
failure does not schedule confirmation. That delayed capture is an ordinary manual Save
at 5.2 s and records every readable window, not only the maximized one. Epoch
cancellation preserves protection.

RestoreProgress keeps pending/applied/verified/failed fullscreen phases separate from
ordinary geometry application. The final synchronous pass summary cannot overwrite
an immediate fullscreen failure. Delayed geometry checks update that same pass, and
stale passes cannot replace newer status. Trace exposes per-operation phases and pass
pending/verified/failed counts without frames/titles. Menu text removes the Space-Safe
Maximize promise. This resolves *Unverified
fullscreen success* within the
observable mode/display scope. Space UUID continuity, Split View, focus and real app
compatibility remain unverified; one snapshot is not a permanent-state guarantee.

## 5. Persistence, Undo and diagnostics

AppDelegate defers Engine construction, AX prompts, menus and observers until
ProfileStartup acquires ProfileWriterLease on ProfileWork.queue. The gate is shared
by bundle launches and direct executable launches using the same profile URL. It
canonicalizes the parent directory and locks profiles.json.lock with LOCK_EX|LOCK_NB;
there is no PID-file ownership heuristic or retry/poll loop. The descriptor is
close-on-exec, the file is regular/non-symlink and mode 0600. The companion is never
unlinked, so atomically replacing JSON cannot split writer ownership across inodes.
Contention reports stderr and exits 75; file/permission/unsupported-lock errors abort
startup with exit 1. No contender reaches Engine, AX prompts, observers or profile load.
`--diagnose` and `--record-topology` are handled before AppDelegate exists and never take
this lease, so both can run beside a running WindowHarbor.

ProfileStore retains the supplied lease and validates that its URL matches before
load/save/recovery. Queued jobs retain the store, so a departing Engine cannot release
ownership before its file jobs finish. Unleased stores remain available for read-only
diagnostics and isolated fixtures; they do not provide interprocess coordination.
This is an advisory protocol for participating writers, not protection against arbitrary
file edits or old binaries that ignore it. Kernel final-close semantics handle normal
exit/crash; leftover lock-file existence is not a stale owner. Primary references are
Apple's [flock(2)](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/flock.2.html)
and [close(2)](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/close.2.html).
The single-writer rule is implemented; independent helper processes test contention,
release and SIGKILL against temporary files.

Engine loads on ProfileWork.queue. Failed load sets loadFailed and blocks capture
writes. Saved database and pendingDatabase are distinct: new captures merge on the
pending snapshot; restoration uses the last applied database after queued saves.
Serial save acknowledgements preserve order; file errors retain the applied snapshot.
This ordering complements the conservative binding/capture admission; it is not a
claim of whole-Space or universal relaunch correctness.

After a failed save: a capture that was skipped because it matched the snapshot in flight is
requested once more; a rebind or a rename carried by that snapshot is marked unsaved again, because
`database` already holds it and a comparison of placements would not show it; and the first admitted
capture that finds the file equal to the layout clears the failure, so it no longer stops Quit.

ProfileStore validates schema/environment keys/frames on load. A display coordinate that no `Int`
can hold is a damaged file, a read error like any other. Save copies the prior
file to `.backup`, atomically writes JSON and sets 0700/0600 permissions. A missing main
with an existing backup now fails load instead of supplying an empty database.
The backup is never adopted automatically; this failure enables explicit recovery.

Recover Saved Layouts from Backup is available only after load failure and does not
require AX trust. The menu confirms replacement/preservation and that no windows move;
commands and automatic-mode toggle are disabled while the file action runs. Engine
sets paused, advances topology/confirmation epochs, cancels captures/verification/
fullscreen work and Undo, then queues recovery behind existing ProfileWork jobs.
The writer lease is retained throughout. A second request is rejected.

ProfileStore reads and validates the complete backup through the same schema/environment/
frame decoder as load before any mutation. It copies an existing regular main file to
an unused `.corrupt`/timestamped sibling (0600), leaving the original in place until
atomic replacement succeeds. Non-regular originals are rejected; preserved copies and
backup are never overwritten. The method returns the already-validated database.
Failure to validate creates no preserved copy and does not change main/backup.

Engine uses the shared normal-load normalization to install that returned snapshot and
refresh placement metadata, clears loadFailed on success, and keeps automatic mode
paused. A topology change during IO does not discard a successfully recovered database;
there is no AX scan or restore during recovery. Failure retains read-failure protection
and offers retry. Healthy profiles cannot invoke this flow. Resume is a separate user
action after completion. Validated backup recovery is implemented and tested with
temporary files/stub AX; real menu interaction and AX compatibility are not accepted.
Schema migrations remain absent.

Undo consumes one epoch/environment-scoped windowed geometry snapshot. The unused
copy of desired placements has been removed: this is not profile-history rollback.
Each new restore pass clears the previous entry; fullscreen-related movements do not
create an Undo entry. The menu says Undo Last Geometry Restore and is disabled during
fullscreen relocation. Mixed passes can only undo their ordinary windowed geometry.

Before observation/writes, Undo protects all snapshot UUIDs in an environment-scoped
learning hold, cancels pending capture/verification and advances a separate locked
confirmation revision. It asynchronously waits for already-queued profile IO to settle
without blocking the AX queue, then restores readable unminimized/windowed matches
with the existing two-write bound and epoch checks after IPC. Unknown/missing or failed
windows retain the hold. Freeze/pause invalidate the single Undo entry but do not clear
existing learning holds. Verified rebinding transfers holds to the new live UUID.

After cooldown, automatic capture skips held UUIDs while still learning other windows.
The hold does not expire with a timer or react to ambiguous AX move-origin signals.
A successful ordinary Restore or verified fullscreen result releases its UUID; a new
explicit Save releases only actually-read UUIDs after persistence or a verified no-op.
Save failure/unreadable readings retain protection. Requests carry the confirmation
revision captured when issued; Undo invalidates older delayed requests and older save
acknowledgements, including no-op confirmations attached to pending writes. Storage
results still apply in serial order, but stale acknowledgements cannot clear a newer
hold. Trace now distinguishes queued IO from saved results and reports staleConfirmation.

These are current-process live-ID holds, not a durable identity or a disk Undo history.
No profile IO or fullscreen toggling occurs in the Undo AX action. Tests cover the
complete restore → Undo → cooldown → reconcile cycle with byte-identical profile and
backup, and confirmation/IO/cancellation cases. Within this scope, automatic learning
no longer overwrites the profile with the frames that Undo brought back;
fullscreen/Space reversal, persistent history and real AX compatibility remain open.

Trace delivery/rotation and diagnostic ZIP work run on ProfileWork.queue. Before a line reaches
`trace.log`, `TraceRepeatFilter` (HarborCore) leaves out the per-scan lines (`[accessibility]
phase=scan`, `[space] phase=read`, `[engine] phase=windowMatching`, `[engine] outcome=unchanged`
and `outcome=skipped`) that repeat the last written line of their kind, ignoring `spaceReadMs`,
for up to an hour; the next written line of that kind ends with `repeated=N`. The filter state
is used only inside ProfileWork.queue blocks, so file order is unchanged; the unified log still
receives every line. Archives
include trace.log, trace.log.1, topology-log.jsonl and topology-log.jsonl.1 when present,
and summary metadata; not the profile JSON. Bundle/display identifiers and recorder hardware metadata
remain present, so archives are not anonymized. Lock files are excluded.

Archiving selects four fixed log filenames plus generated summary and README-PRIVACY.txt.
The README lists only logs actually included and explains voluntary sharing, identifiers,
verbatim legacy content and the absence of anonymization/upload. Sources are opened
O_NOFOLLOW/O_NONBLOCK and checked with fstat for regular files; directories, symlinks
and FIFOs fail before packaging. File contents stream into private staging in 64 KiB
chunks, without copying xattrs/resource forks/ACLs. Ditto also disables those metadata.
The archive reads profiles only for status/environment/placement counts, not window
records; backup/recovery/unrelated files are never selected. Existing log lines keep
their identifiers and text, including legacy content. ZIP 0600/directory 0700 are access
permissions, not encryption or anonymity; ZIPs remain until the user deletes them.

The menu result labels a local archive as containing identifiers. Support starts with
versions/reproduction steps; users may choose a minimal reviewed/redacted excerpt.
Full-archive sharing requires an explicitly agreed recipient/private channel. AXIdentifier
is opaque, potentially sensitive local profile data; neither logs nor summary export it
as a field, and profiles/backups are not routine support attachments. This is a data-handling
policy, not a claim about every application's AXIdentifier values. See the
[sharing procedure](../diagnostics/local-archives.md).
No automatic redaction or network service is added.

TopologyRecordingPipeline admits up to 256 pending events under a short counter/enqueue
lock. Receipt time, sequence and burst epoch are assigned before async main delivery;
dropped events still advance sequence/epoch, with droppedEventsBefore on the next accepted
row. Main samples public CG/NSScreen data and records sampledMonotonicTime afterwards.
Those fields describe later observation, not the callback instant. Ordered main blocks
enqueue JSON encoding, append, rotation, errors and lease release on ProfileWork.queue.
No main.sync, per-event fsync, AX queue or polling loop is introduced. Sampling avoids
Displays.snapshot and its incidental trace writes. Startup acquires an independent lease
for topology-log.jsonl before installing observers; another cooperating recorder fails.

TopologyLogStore enforces 2 MiB per file, rotating current to .1 and replacing the older
generation. Startup/append cap oversized legacy files using a bounded tail read and whole
rows; old discarded history is not retained elsewhere. Oversized events and non-regular
log paths are rejected. Directory/files remain 0700/0600. Pending events may be lost on
forced termination, and trailing drops have no persisted count until another event is
accepted. Recorder IO is fixed within the isolated queue/storage scope; real display
transitions are not accepted.

`--diagnose` prints version/display count/AX trust and exits before Engine; its display
snapshot may log a unified event but does not append the local trace. `--record-topology`
is a long-running separate recorder without AX or restore, writing the two bounded JSONL
files and a companion lock, without creating incidental display trace events.
Neither command proves window restoration.

Bundle identity is now `info.mind-tech.mac.windowharbor` by maintainer choice, matching
the reverse-DNS form of mind-tech.info. The same string is the TraceLog subsystem and
the planned Sparkle key account; the isolated probe uses the child identifier
`info.mind-tech.mac.windowharbor.sparkle-packaging-probe`. Archive validation requires
the new app identifier and rejects the prior development identity. Profile paths stay
fixed under Application Support/WindowHarbor, independent of bundle ID; schemas,
window identities and queue ownership are not changed. Accessibility/login-item
continuity is not assumed across the identity change. No profile, Keychain entry or
login-item registration is modified by this configuration change.

No system logging profile is checked or bundled. Optional manual research and removal
of older installed profiles are documented in [diagnostics](../diagnostics/README.md).
Both app build scripts copy Resources/AppIcon.icns into Contents/Resources before
signing. CFBundleIconFile selects that original three-window artwork for the bundle
and Sparkle's standard UI; Tools/GenerateAppIcon.swift regenerates all icon sizes
using AppKit, followed by iconutil. The status menu starts with its live status or
Accessibility requirement, without a redundant app-name header.
Login items are enabled only by user action. The build defaults to host-architecture
ad-hoc signing. ZIP names use actual Mach-O architecture and a development suffix;
unexpected multi-architecture output is rejected. The project's MIT license is copied
to Contents/Resources/LICENSE.txt before signing, so the development ZIP carries the notice.
Release metadata (`RELEASE_VERSION`, `BUILD_NUMBER`, `SOURCE_COMMIT`, supplied together)
is validated and stamped into a temporary plist before compilation; the tracked template
is not modified. It adds the full release version and commit fields, maps the numeric
base to CFBundleShortVersionString and the increasing build to CFBundleVersion. Release
Versioned ZIP names use WindowHarbor-<version>-<architecture>.zip; the build number
and development signing status remain in the app, manifest and release notes.
Unversioned local ZIPs retain their development suffix. A fresh
staged bundle is signed and archived before replacing the previous local output.
Optional EXPECTED_ARCH rejects a mismatched binary. Local builds without this metadata
retain the plist defaults and existing development ZIP names.
Developer ID/notarization/another-Mac AX identity remain future release work; see
[release instructions and deferred signing](../releases.md) and [manual acceptance](../limits.md).

## 6. Test boundaries and evidence

Engine accepts optional profile URL, WindowRegistry, trust, trace, clock, fullscreen
AX closures, scheduling and running-process-launch boundaries. Production uses the
same serial AX queue, real registry/AX, Accessibility trust, local TraceLog and Date;
there is no concurrent AX queue or new polling loop. Tests supply inert handles,
synthetic displays, virtual fullscreen delays and temporary profiles/backups.
They cover capture admission, callback cancellation/replay, accepted-but-ignored
requests, wrong/unknown final modes or frames, ambiguous destinations, failures
and Maximize. A subsequent automatic capture runs after cooldown and
compares profile/backup bytes under quarantine. Undo tests also cover repeated reconcile,
explicit/no-op/failed/unreadable Save, old queued requests and in-flight save acknowledgements,
per-window learning, safe rebind transfer, pause and freeze during IPC. Core tests cover pure verification,
identity ambiguity, modes, duplicate preservation, the hold predicate, retention,
saved-setup summaries and persistence. Saved Setups tests build the window from synthetic
summaries (rows, current mark, bounds, refresh, empty and wrapped cases) and check that
Engine publishes summaries on main after load and after a save. Engine retention tests use a fake registry and an injected process list:
a new window is learned beside rows of closed windows, which are removed only after
cooldown; rows of a running launch and recent identifier rows survive; an unseen window
of the same running launch still withholds a candidate without a reference; an empty
process list removes nothing. Profile-folder tests
hold the file queue, prove the action returns and Engine.queue still runs, verify 0700
and unchanged profile/backup bytes, and check main-thread success/error delivery.
They do not launch Finder or the real app. A separate Engine regression restores two fullscreen windows of one bundle despite
an ordinary window already being available, both together and in later arrivals. It
checks separate verification and unchanged saved profile/backup bytes; synthetic registry
reachability is not real Space discovery. Real AX animation
and app compatibility remain outside acceptance.

The [macOS CI workflow](../../.github/workflows/ci.yml) runs the canonical hook/Swift
checks and ad-hoc app packaging on `macos-15` for main pushes, pull requests and manual
dispatch. Runner OS/architecture, Xcode and Swift versions are logged; the hosted image's
default toolchain is not version-pinned. Official checkout/upload actions are pinned to
full commit SHAs, with read-only contents permission and no persisted checkout credentials.
CI runs the Beta with `--diagnose` only. It needs no custom secrets or AX permission.
Development ZIPs are retained for seven days. The [first public CI run](https://github.com/zalexo/WindowHarbor/actions/runs/50135885366)
passed on 17 December 2026. Compatibility with real windows remains unverified.

The maintainer published the [first snapshot](https://github.com/zalexo/WindowHarbor/commit/e13a99148c0576bc86eb84c447be50635740127a)
with `scripts/publish.sh`. Each publication creates a single commit from `main`,
omits the paths in `.publish-exclude`, uses a separate noreply identity and creates
no tag. See [the release guide](../releases.md#publish-the-source-to-the-public-repository).

The separate [test release workflow](../../.github/workflows/release.yml) accepts a
manual version only on main, builds only in a public repository (its first step reads
the visibility from the GitHub API and stops the run anywhere else) and checks out the
exact dispatch SHA. It pins Xcode 16.4
on native arm64 macos-15, runs the canonical checks and release-tool regressions, then
builds an ad-hoc candidate. Public builds and private tests share the
[release workflow counter](../releases.md#shared-build-counter). The release tool
checks the workflow ID and uses the assigned run number plus 9. A private build
dispatches a reservation with fixed inputs and reads back that exact run. Both
hosted jobs skip reservations. The Mac alone checks both release histories.
Public jobs use the public repository token and check public history only.
The tool validates `X.Y.Z` or `X.Y.Z-beta.N` and build numbers from 2 to 9999.
Public releases run serially. Reservations have their own concurrency groups.
Bundle identity, ZIP integrity, actual
arm64 architecture, Mach-O macOS 14 target and ad-hoc signature are verified without
launching the app. A manifest records source/toolchain/signing status and ZIP SHA-256.
Verified files are retained for seven days and transferred to a separate job that
rechecks history/integrity before creating a draft prerelease with the exact source SHA.
Only that job has contents: write; no custom or Developer ID secrets are used. The
workflow never publishes automatically. Drafts require repository write access to view;
publishing in a public repository makes the assets public. Intel and notarization remain
deferred. Only the experimental Beta includes Sparkle.

The maintainer's Sparkle implementation and acceptance plan
tracks the opt-in experimental Beta separately from the ordinary non-Sparkle release.
Sparkle 2.10.1 is pinned in Package.swift/Package.resolved. The Beta builder uses a
separate scratch directory and explicit Debug graph, embeds the official framework,
helpers and license, and ad-hoc signs the host with the Debug-only Library Validation
entitlement. Normal build/test scripts clear the opt-in flag and manifest cache; the
ordinary release does not link/embed Sparkle or carry that entitlement. Visible name
is WindowHarbor Beta, local output dist/WindowHarbor-Beta.app, executable WindowHarbor.
Resources/AppIcon.icns is selected by CFBundleIconFile in both app builds.

ApplicationUpdater owns one lazy driver independently of recreated menu items.
Native controller creation/start occurs on the first explicit menu command. KVO
availability updates main, busy clicks do not create another check, and failed startup
is retryable. ManualUpdatePolicy consumes one foreground-check ticket and requires a
direct HTTPS archive URL with no URL credentials for installation. Standard Sparkle UI
handles user consent/download/install/relaunch; no informational download-page fallback
is selected. Beta/default channels are accepted. Automatic checks/downloads/install and
system profiling are NO, with no custom feed parameters or permission prompt.
SUVerifyUpdateBeforeExtraction is YES: EdDSA verification precedes archive extraction.
The public key is the maintainer-supplied canonical base64/32-byte Ed25519 key; its
matching private key remains in Keychain and is not exported/read by these changes.

Quit and Sparkle use AppDelegate.applicationShouldTerminate/terminateLater. A single
in-progress request owns the reply; main remains responsive. Engine first checks
profile readiness, transition/fullscreen operations and recovery on its existing AX
queue. Busy refusal leaves producers/current operations untouched. Accepted shutdown
closes admission under a lock, advances epoch/confirmationEpoch, cancels deferred and
scheduled capture/verification and removes AX observer run-loop sources. Manual Save
cannot bypass stopping. On main, stopProducers invalidates sampling, timers and both
notification centers, closes metadata-read admission and stops the display callback.
DisplayMonitor uses one stable C callback and a short lock to ensure an in-flight CG
callback finishes enqueueing before stop returns; it performs no AX/disk IO. Queued
producer callbacks are gated by sourcesStoppedForTermination, so a busy preflight
cannot drop a topology-settle event and leave learning frozen. User actions and menu
refresh are gated separately by terminationInProgress, including already-open About
controls and queued Finder/archive presentations, avoiding late snapshot/trace IO.

Drain ordering is AX checkpoint -> profile IO fence -> AX save acknowledgements ->
final profile IO fence -> main reply. ACKs are applied during stopping and their trace
writes are drained too; retries and stale afterProfileSaves work cannot start new
capture. Production uses ProfileWork.queue; Engine accepts an injected serial IO queue
only so fixtures can hold/drain IO without blocking unrelated tests. No new runtime AX
queue or polling loop is added. A failed latest profile write cancels termination,
restores the previous paused state, resumes sources and uses existing topology sampling;
there is no forced Save or force quit. A later successful save clears that failure, and so does
an admitted capture that finds nothing left to write. When sources resume, the next scan creates new
AX observers and subscribes the windows already in the registry again (`startObserving`). ProfileStore retains the writer lease until process exit. Startup termination
is fenced on profile IO and its ready callback cannot construct Engine after a pending
quit. SpaceMetadataMonitor stop discards pending work and invalidates old completions;
resume cannot revive a stale result.

scripts/check-sparkle.sh remains an isolated framework/embed/ZIP/load check with no
updater. scripts/check-sparkle-update.sh exercises actual upstream Sparkle A -> B using
toy bundles, ephemeral CryptoKit signing material, localhost-only feed and an automatic
test user driver. It verifies download/signature/extraction, terminateLater with async
approval, installation, a new PID/build and deep/strict signatures. No real app, AX,
user profiles/windows or existing Keychain keys are involved. Native no-update UI was
confirmed manually by the maintainer. Actual WindowHarbor A/B update, profile/AX
continuity, Gatekeeper bootstrap and supported OS compatibility remain unaccepted.

The feed source is in the separate zalexo/site checkout at
publish/wh/updates/arm64/appcast.xml. Site commit 9aacd98 published an empty channel on
14 November 2026 with maintainer approval; both deploy stages and live 200/application/xml
source equality were verified. There are no release entries yet. Real archives must be
signed with the maintainer's Sparkle key, made accessible, and referenced with matching
build/signature/length before feed publication. Automatic cross-repository delivery,
CI key setup and Developer ID/notarization remain separate steps. Primary sources:
[Sparkle setup/signing](https://sparkle-project.org/documentation/),
[SPUUpdaterDelegate](https://github.com/sparkle-project/Sparkle/blob/2.10.1/Sparkle/SPUUpdaterDelegate.h),
[AppKit termination](https://developer.apple.com/documentation/appkit/nsapplicationdelegate/applicationshouldterminate(_:)).

## 7. Policy and plans

`AGENTS.md` requirements take precedence over historical research. Both source modules
and the documents in `docs/` must remain synchronized with this document/HLD. The optional local
pre-commit hook checks paths only and must be installed explicitly; `.cursor/` is ignored.
The tracked check is `scripts/hooks/pre-commit`. `scripts/install-hooks.sh` clears
inherited repository/index redirection variables, selects its own checkout, and asks Git for
the effective absolute hooks directory, then appends the leaf name without following
an existing pre-commit symlink. It supports linked worktrees and local/worktree-scoped
hooksPath. Inherited global/system/command paths are refused to avoid installing a
repo-specific policy for unrelated repositories. Git config is never rewritten.

An identical executable regular hook is reused; disabled hooks are not re-enabled.
Any other file, symlink or directory is refused unchanged, with instructions for manual integration. New hooks
are prepared in the same directory and published using link(1), which fails if the
target appeared meanwhile. This avoids overwrite races and leaves no partial hook;
the temporary name is removed on exit. The payload and explicit bypass retain the
previous path-check semantics. `scripts/test.sh` runs the installer regression script
before Swift tests. Only disposable repositories/worktrees/configuration are used.
Local hooks still do not provide CI or content review.
The promotional page is maintained outside this repository; the tracked website/ copy
has been removed. This change does not deploy or alter the separate site. Promotional
backlinks are not part of the app's About UI; the explicitly chosen technical appcast
URL and cross-repository feed plan remain documented. Historical website references
point to their original Git snapshot rather than a deleted local directory.
The obsolete `AX.activateApplication`, FocusSweepPlanner, sweep trace factories and
fullscreen-idle callback branch have been removed. Capture's unused preferred PID
and the passive inspector's unused rebind-candidate result are gone; the preferred
PID remains in Maximize, where it selects the intended app. No active app sweep is
introduced.

The maintainer's verification log separates core tests/build evidence from manual AX
acceptance. Whole-Space movement, verified identity/membership, Space-level settling,
user-intent discrimination, monitor aliases, schema migration and longer history remain
plans. This description does not approve known defects or expand permissions for
private APIs, title/document reads, SIP changes or tests on the user's real windows.
