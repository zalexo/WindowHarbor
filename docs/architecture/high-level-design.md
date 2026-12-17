# WindowHarbor — High-Level Design

> **Canonical HLD.** Reviewed 12 November 2026; includes bounded recording, explicit local archive privacy,
> narrowed learning holds, saved-row retention, the Saved Setups window and removal of the
> fullscreen-to-maximized conversion preference.
> Update this HLD and/or [Architectural Design](architectural-design.md) in the same
> commit as changes under `Sources/`. `AGENTS.md` requires this; the optional local
> check is installed explicitly with `scripts/install-hooks.sh` and checks paths, not content.
> Installation resolves Git's effective hooks directory, preserves foreign hooks and
> refuses inherited shared hooks paths; a clone does not install the check automatically.

## 1. Purpose and implementation status

WindowHarbor is a resident Swift/AppKit menu-bar prototype (`LSUIElement = true`). It
learns open-window geometry for each exact display environment and attempts to
restore it when that environment reconnects. The manifest declares macOS 14+;
the ordinary release runtime and HarborCore still have no third-party dependencies.
The build package pins Sparkle 2.10.1 for an isolated probe and an opt-in local Debug
WindowHarbor build. Only that Debug app links/embeds Sparkle with Library Validation
disabled; the ordinary release has no such dependency/entitlement. The Debug menu now
offers a lazy manual update check and native download/install/relaunch. Installation
uses asynchronous AppKit termination and an Engine/profile IO drain; an isolated
Sparkle A/B fixture passed, while a real WindowHarbor A/B update is not yet accepted.

The maintainer selected `info.mind-tech.mac.windowharbor` as the permanent bundle
identifier, also used for the planned Sparkle key account and unified-log subsystem.
This pre-updater identity change can require a new Accessibility grant; it is not
proof of permission continuity. The fixed local WindowHarbor profile directory and
schema remain unchanged; no key or login item is created/migrated automatically.
The maintainer-supplied Sparkle public key, selected HTTPS feed URL and explicit
manual-only settings are now staged in Info.plist. The local Debug variant creates
a Sparkle controller only after Check for Updates, not at startup. Format validation
does not prove that an archive has been signed with the matching private key.

The motivating report is cable hot-unplug/replug leaving native fullscreen windows
on an unexpected monitor, sometimes followed by macOS moving them back. This is a
reported scenario, not a universal description of macOS behavior. Retention of the
same Space UUID has not been measured. Wake was reported to work for the user.

**Implemented:** live AX registry, display profiles, observation/learning, bounded
geometry writes, delayed geometry verification, single-step geometry Undo, local
persistence, heuristic relaunch rebinding and an experimental fullscreen path.
**Not accepted as solved:** reliable relaunch identity, preservation/movement of the
same fullscreen Space, Split View, focus preservation and the manual compatibility
matrix.

## 2. Runtime boundaries and known deviations

![WindowHarbor, its three execution contexts, the macOS services it uses and its local files](diagrams/system-context.svg)

*What WindowHarbor talks to. Every file is local; private system calls only read. Only the opt-in Beta Debug build can fetch an update feed, and only after the user chooses Check for Updates.*

| Boundary | Current implementation | Remaining qualification |
| --- | --- | --- |
| Main thread | AppKit menu, NSScreen snapshots, notifications and Finder/error UI | Profile-folder creation/permissions run on the profile queue; opaque system UI latency is not measured |
| Serial AX queue | Window IPC with 0.25 s messaging timeout, registry and Engine state | Per-process AX budgets remain absent; Spaces preference files are no longer read by Engine |
| Serial profile queue | Profile load/save/backup, trace/topology append/rotation, diagnostic ZIP, read-only Spaces metadata and the Space-read marker file | Ordered file work is separated from window IPC; overall per-process AX budgets are absent |
| Window identity | Live UUID per PID/launchDate/CFEqual AX element, with scoped numeric lifetime corroboration | Relaunch rebinding is conservative and may refuse uncertain windows; durable identity remains unverified |
| Spaces visibility | Accessible elements plus cached live handles; separate passive fullscreen/display record counts. A read of the private Space map at launch and, when it is ready, once per window scan on the serial AX queue. The readings feed the trace, the window tracker and one menu line ("n windows on other desktops"). Restore uses them in one case: it waits when writing a frame would carry a windowed window off a hidden desktop to another display, and says how many windows wait. Learning stores each window's desktop beside its frame; the stored value changes no decision | No complete, fresh, verified Space inventory; windows on desktops never shown are reached through a private read-only call (found 6 of 10 in the probe) and the rest are only counted; no active focus sweep; placing a window on a chosen desktop is not done; verified on macOS 26.7.1 only |
| Privacy | Local profile storage, no telemetry/server; Debug sends an HTTPS appcast request only after a user command; AX adapter does not request title/document attributes or screenshots | System profiling/custom feed parameters are disabled; hosting still receives ordinary HTTP metadata. AXIdentifier is opaque; diagnostic identifiers are not anonymized. Passive metadata cannot create identities or confirm restore |

Profile safety now includes a shared capture admission policy: both manual and
automatic learning are blocked during transitions, cooldown and self-generated
fullscreen relocation. Automatic pending restore may observe during cooldown without
learning. Deduplication only merges repeated records of the same registry UUID/bundle;
geometry never collapses different windows. A unique composite of boot session, owning
process PID/launch date and public CG window ID can recover the same system window after
AX element replacement or observer restart. It first requires an unambiguous live AX/CG
correlation from two stable numeric snapshots. Otherwise rebinding still requires unique
meaningful AXIdentifier, known compatible mode and normalized geometry agreeing within 0.02 per field. No recency/order
or geometry-only fallback remains. These checks limit automatic matching rather than
proving universal relaunch identity.

A live window is withheld from automatic learning only while one of those two paths
could still bind an unresolved saved row to it: an equal but ambiguous reference; a
window without a reference yet, of the same process launch, whose saved system window
is not known to be gone; or the same meaningful AXIdentifier, unique among that
application's saved rows, while the window's mode and frame do not already rule that
binding out: a window read in another mode, or more than 2% away from the saved
frame, is learned as its own row. A saved row that can never be this window (a closed window,
an earlier launch of the application, a legacy row without reference or identifier)
does not block it, so new windows are learned as their own rows. Windows of one process
that share a frame cannot be told apart one by one; when they are provably a known set of
system windows and their saved rows all restore identically, the rows are bound to the
group in a fixed order, because every pairing gives the same layout. Previously one stale
row withheld every new window of its application until a manual Save.

The profile-folder command now prepares its directory and permissions on ProfileWork.queue,
then returns success/error to main for Finder or alert UI. A busy file queue does not
block the calling menu action or the AX queue; opening the folder does not modify profile
or backup contents. This closes the identified normal-app file IO paths on the main
and AX queues. The separate recorder now also delivers IO asynchronously on the
existing profile queue; this is not a claim of zero internal filesystem work inside
AppKit/Finder.

The obsolete activation helper, sweep planner/log events and idle callback path have
been removed. Capture no longer accepts an unused preferred PID. The passive profile/handled-ID
path has subsequently been removed entirely; metadata is now read for a separate, unverified UI observation on the profile queue. Full-scan pruning options were also
removed: no current observation proves that all Spaces of an app were visited.
This cleanup preserves the existing live registry and user-triggered Space catch-up;
it does not resolve the separate matching or fullscreen defects.

A bounded in-memory history (256 retired identities, no dead AX handles) preserves
registry UUIDs across destroy/recreate when fresh scoped evidence uniquely identifies
the replacement. Process termination/relaunch invalidates those references. These are
existing-window lifetime references, not durable document identity. Optional evidence is
saved through normal admitted profile IO; legacy profiles load without it. Legacy rows
without a reference are not guessed: nothing can match them, their windows are learned
as new rows by ordinary admitted capture, and the old rows fall under the retention
rule in section 4. Spaces preferences remain a separate unverified UI source.
No raw titles, screenshots or private WindowServer functions are used.

## 3. Operational lifecycle

![Startup, observation, display change, restore or learning, and where the menu commands enter](diagrams/lifecycle.svg)

*The lifecycle described below, with the menu commands at the points where they enter.*

1. **Startup:** acquire an exclusive profile writer lease on ProfileWork.queue before
   creating Engine, requesting Accessibility or installing observers. Contention exits
   with stderr/status 75; other acquisition errors exit 1. Then request/check Accessibility trust. Initial trusted settle adopts the
   display environment and marks saved entries handled without invoking restore.
   Subsequent captures may rebind and learn current positions. A 1.5 s timer refreshes
   trust; a system logging profile has no role in readiness.
2. **Observation:** AX notifications (create, focus, move, resize, minimize, destroy)
   and application launch/termination schedule capture with 0.6 s debounce. The existing
   20 s reconcile refreshes visible areas and requests the same debounced capture.
   Capture includes accessible/cached windows using live-registry identities, merges
   eligible placements, and in the same admitted write removes rows that nothing can
   bind to a window again (section 4).
3. **Display transition:** a callback advances epoch immediately and queues freeze.
   The main-thread sampler accepts three consecutive equal usable environment keys
   at 1 s intervals; it has bounded retries. This tests physical geometry, not Space
   readiness or completion of macOS self-restore.
4. **Known environment:** eligible saved windows enter pending restoration. The Engine
   tries reachable live windows; preferences metadata cannot confirm restore. A Space
   change or the activation of another application schedules an ordinary capture after
   0.35 s: it restores still-pending windows that became reachable and otherwise learns
   under the usual admission. A catch-up restore starts a new 5 s cooldown. The delay
   is not an end-to-end latency guarantee. A saved window matched to its live window more
   than 30 s after the settle began is not restored: it is learned where it stands.
   When an application's only window closes and within a minute one new window of the same
   application appears, as after an update, the new window takes the old one's saved places in
   every display setup. A window that was there all along, minimized or on a desktop that
   was not shown, is not a replacement. Titles are not read; applications with several
   windows are not covered.
5. **Geometry restore:** up to two frame-write attempts with immediate readback.
   A delayed check is scheduled after 1 s for eligible windowed candidates; drift is
   quarantined. The learning cooldown is 5 s, with captures commonly scheduled at 5.2 s.
   A quarantined window is learned again once the user moves it or turns fullscreen on
   or off while the displays stay put.
6. **Manual commands:** Restore, Save, Undo and Maximize are available separately from
   automatic mode. Manual Save obeys transition/cooldown/relocation admission and
   only confirms successfully read windows after successful persistence in the same epoch/environment.
   Once admitted it records every readable window, including quarantined, Undo-held,
   pending and withheld ones; that is its purpose. A verified Maximize schedules the same
   manual Save 5.2 s later, for all readable windows, not only the maximized one.

The fullscreen branch requests exit, moves geometry and requests re-entry. It can run automatically on reconnect; it is not isolated behind a
research-only opt-in switch. Delayed readback checks observable mode,
minimized state and destination; request acceptance alone is never counted as verified.
A window read as still windowed gets the entry request again, at most three times within
four readbacks, because recorded relocations lost that request while exit and move had
worked.
Unknown, wrong or ambiguous readings retain quarantine. This does not prove retention
of the same Space, Split View, unchanged focus or compatibility with real applications.
The former "Convert Fullscreen to Maximized on Restore" preference, its menu item and
its restore branch were removed on 12 November 2026: it had never been enabled on the
owner's machines and only added a second destination to this branch.
The Maximize Frontmost Window command is separate and remains; the menu does not promise
Space-safe Maximize. Each delayed fullscreen step now checks a
unique operation ID and epoch. Cancelled or repeated callbacks cannot finish a newer
operation; concurrent windows keep learning suspended until every active owner has
finished. This is covered with stub AX and virtual time, not real-window acceptance.

Fullscreen status distinguishes pending requests from verified mode/display results;
a failure remains visible in the pass summary. Automatic learning cannot accept
intermediate or failed fullscreen frames. Geometry applied is counted separately.
Automatic learning keeps the saved display of a fullscreen window unless the window
was read on another display twice in a row after a reading on the first one, with no
display change, restore pass or relocation in between; that first reading may be of the
ordinary window, so a window made fullscreen on another display is learned there; a window merely found elsewhere
after a transition, or read elsewhere once, keeps its saved display. The Space map is a
second witness: a fullscreen Space seen moving to another display between two map reads
with no display event and the same displays counts as the user's move, even before the
first window reading. At launch the screen is the layout: until the displays change,
the first reading of each fullscreen window is taken as it stands, whatever was saved
before, so a move made while the app was not running is kept.

## 4. Persistence and diagnostics

Normal app startup supports one cooperating writer per profile session. A persistent
companion lock file uses nonblocking exclusive flock, held before load through the
last queued file operation. The JSON can be replaced atomically without releasing
this lock. The kernel releases it when the final descriptor closes; the lock file is
not deleted. Read-only diagnose and the separate topology recorder bypass this gate.
This is advisory coordination between participating versions, not a filesystem access
control mechanism.

Profiles are schema-1 JSON under `~/Library/Application Support/WindowHarbor/`, keyed
by display UUIDs and rounded geometry in points. ProfileStore sets directory mode
0700 and file mode 0600, copies the prior file to `.backup`, then atomically replaces
the main JSON. Failed load blocks learning writes; a missing main with an existing
backup is a recoverable failure, not an empty database. Recovery is explicit through
a menu available after read failure. It validates the backup with the normal decoder,
preserves the current regular file as a separate private copy, then atomically replaces
the main file without changing the backup. Invalid backups leave both files untouched.
Engine installs the validated snapshot without restart or AX work, cancels old operations
and remains paused until the user resumes. Duplicate requests and recovery on a healthy
profile are rejected. Undo stores only windowed geometry
in memory. It restores prior frames while retaining the desired profile: affected live
UUIDs are excluded from automatic learning after cooldown, including failed/unreadable
Undo attempts. A later explicit Save clears that hold only for successfully persisted
readings (or a verified no-op); a successful Restore also releases it. Other windows
continue learning. Older delayed/manual confirmations cannot accept the new Undo state.
Fullscreen/Space reversal and persistent Undo history remain unsupported.

Saved rows are no longer kept forever. Inside an ordinary admitted capture (never
during a transition, cooldown or self-generated relocation, and only for the active
environment's profile) a row is removed when all of these hold: its registry identity
is not alive; the process launch named by its lifetime reference is no longer running
(the application quit or relaunched, or the Mac rebooted) or it has no reference; and
it has no meaningful AXIdentifier, or it has not changed for more than 30 days, or a live
window of the same application already has a row with that identifier. Windows
of running applications, including those on unvisited Spaces or behind a hung
application, are never removed, and geometry plays no part. An empty process list is
treated as unavailable evidence and removes nothing. The removed rows could not have
been restored by any implemented path; only the single `.backup` generation keeps the
previous file. The 30 days count from the row's last change, because schema 1 has no
"last seen" field. Trace reports counts only.

Local trace rotates at 2 MiB per generation. The lines every window scan writes (the
accessibility scan, the Space read, window matching and an unchanged or skipped capture) reach
the file only when they differ from the last line of their kind, apart from the measured
duration, or after an hour; the written line then ends with `repeated=N`. All other
lines, and the unified log, keep every line. The topology journal has two generations
capped at 2 MiB each. Recorder startup caps legacy oversized topology files to complete tail
rows. Up to 256 recorder events may await main sampling/profile IO; excess events are
dropped with sequence gaps and a count on the next admitted row. Callback receipt time
is distinct from the later display sample time. Callback/main never wait for recorder
file IO; NSScreen is sampled asynchronously on main, without the Displays.snapshot trace
side effect. A separate journal writer lease prevents competing recorder rotations.
This is a best-effort local journal: forced exit may lose queued events, and real hotplug
latency/compatibility remain unmeasured. Diagnostic archives include both generations of
trace/topology logs and summary metadata, not `profiles.json` or lock files. They retain application
and display identifiers. Each archive includes README-PRIVACY.txt with its actual file
inventory, non-anonymity notice and voluntary sharing procedure. Only regular log data
forks are copied; links/directories/FIFOs are rejected and xattrs/resource forks/ACLs are
excluded. Logs remain verbatim, including legacy contents. AXIdentifier is treated as
potentially sensitive local profile data, not routine support material. ZIPs stay local
until the user chooses to share/delete them; no automatic expiry/upload/redaction exists.
See [archive privacy](../diagnostics/local-archives.md). `--diagnose` exits before Engine
creation; `--record-topology`
is a separate disk-writing recorder without AX/restore and is not a Space inventory.

The app does not inspect/install/bundle a system logging configuration profile.
The optional [manual research profile](../diagnostics/README.md) enables system-wide
private logging and must be removed manually after use, including older installations.

## 5. Evidence and future work

The menu has a Saved Setups item with the number of saved display setups. It opens a
separate window with one row per setup: display names, saved-window count, last change,
and a mark on the setup connected now. The rows come from the database Engine already
holds in memory, published to main after each load and successful save; the window adds
no file read, AX call, scan or timer, and shows no window identity, identifier or title.

Read-only Spaces observation is shown in About only, independently of AX counts; its
menu line was replaced by Saved Setups. The existing profile queue reads at most 2 MiB
from com.apple.spaces.plist when About opens and after completed AX scans while About is
visible; requests coalesce with no extra polling or AX scan.
Fullscreen tile and display-entry counts can include stale/disconnected records or
overlap AX windows, so they are not summed. Connected displays still come from NSScreen.
Missing/unreadable/invalid/unsupported/oversized inputs are shown as unavailable, not zero.
No titles or raw records are logged/persisted.

Metadata cannot confirm restore or prove freshness/coverage. Its typed result
separates unsupported schema from recognized empty metadata and reports incomplete entries.
An Engine regression covers one ordinary and two fullscreen windows of the same app,
including separate arrivals; unavailable windows keep their saved placements and pending
work until live elements become accessible. This does not discover unseen inaccessible
windows or prove a full Space inventory.

The current distribution scope is a source prototype plus manually requested Apple
Silicon development candidates for the maintainer and testers. Development happens in
a private source repository; a script publishes the files of `main` to the public
repository as one commit per publication. The [first public snapshot](https://github.com/zalexo/WindowHarbor/commit/e13a99148c0576bc86eb84c447be50635740127a)
went live on 17 December 2026. A separate GitHub workflow in the public repository runs
tests/builds on native arm64, stamps a chosen version, increasing numeric
build and exact commit, verifies the archive and prepares a draft prerelease. It never
publishes automatically or launches the app. Intel releases are deferred because no
manual test hardware is available. Developer ID and notarization remain deferred;
ad-hoc candidates can be blocked by Gatekeeper and do not promise Accessibility
permission continuity. The opt-in WindowHarbor Beta app uses Sparkle with manual-only
checks/download/install, no system profiling, HTTPS archives and EdDSA verification
before extraction. The ordinary non-Sparkle release signing remains unchanged.
Quit and update installation share applicationShouldTerminate/terminateLater. Engine
rejects busy transitions, fullscreen or recovery before disturbing producers; accepted
termination closes admission, stops event sources, drains profile IO, AX acknowledgements
and final trace IO, then replies on main. Failed writes cancel termination and restore
working state, until a save succeeds or nothing is left to write. Pausing in the middle of a
settle or of a fullscreen move does not block Quit. No forced Save/force quit is used, and the writer lease stays held until
process exit. The maintainer's update plan separates implemented paths, the isolated A/B proof and
pending real-app/release acceptance.
See [release instructions and deferred signing](../releases.md),
[unaccepted manual compatibility](../limits.md). The promotional page is maintained
outside this repository; the tracked website/ copy and About website action are removed.
This does not remove the separately chosen technical appcast URL from the update plan.

The maintainer records the latest code checks in a verification log kept in a private
source repository; no number
of passing core tests is a fullscreen or hotplug acceptance result. A whole-Space
Mission Control adapter, two-level settling and verified Space identity remain
research and plans. SIP changes, code injection,
private calls that move windows or Spaces, telemetry and automatic login-item enablement
remain excluded by project policy. Policy now allows read-only private Space calls while
SIP stays enabled. Implemented so far: a typed Space map, an
availability check at launch, a link from each window to its system window number, a read
of the Space map and of each window's Space inside every scan, truthful tracking of whether
a window's desktop is shown, one menu line, one restore rule and stored desktop evidence.
The rule: a windowed window on a hidden desktop that belongs to another display than the saved
one is not moved until its desktop is shown; every unknown or doubtful reading restores as
before. The stored evidence (a desktop UUID and position per window, plus the desktops of each
display and the boot time of the Mac) is written with the frame and is trusted only while the
boot time matches; it changes no decision. Neither is verified on real displays, and neither
places a window on a chosen desktop.
Since 16 November 2026 there is also a targeted search for windows on desktops never shown, through the
private read-only `_AXUIElementCreateWithRemoteToken`, only for processes with a listed window on a
hidden desktop that no element is linked to, inside scans that already happen, in slices of at most 60 ms
per process and 120 ms per scan, each process resuming where its last slice stopped. A found window joins the registry like any other and obeys the same
waiting rule; frames are still written through public Accessibility. Fakes only; not yet checked on
real windows.
