# Test data and boundaries

Fixtures are authored synthetic examples, not exports of user profiles or preferences.
On 11 November 2026 the Spaces parser fixture was rewritten with repeated-digit UUIDs,
`Fixture` display names, invented geometry/PIDs/window IDs and `example.fixture.*`
application IDs. The previous values' provenance was unknown; this rewrite makes the
current inputs explicit without making a claim about historical data.

Other fixtures use obvious placeholders, fixed invented IDs/values or fresh UUIDs and
temporary directories created during each test. A fake title string is deliberate
input to prove the metadata parser ignores that field; it is not a user window title.
Tests must not read actual user profiles/logs/preferences, inspect real windows or run
restore against them. Engine scenarios inject inert handles, registry, AX functions,
clock/scheduling and temporary storage; those scenarios are not real app compatibility.

Time in Engine tests is virtual. Pass `EngineDelays` as `scheduleWork` and move it with
`advance(by:)`; fullscreen steps have `VirtualFullscreenTime`. Do not wait for a real delay of
the Engine: on a busy machine it fires at another moment than on a quiet one.

Keep this policy when adding fixtures. Do not paste raw profiles, diagnostic archives,
window titles, URLs, display serials or workstation dumps into test sources. The maintainer records
actual test results and compatibility limitations in a verification log kept in a private
source repository.
On 11 November 2026 the maintainer explicitly chose to retain Git history, including
existing author metadata and previous values. That decision does not anonymize history.

Window lifetime tests use invented boot UUID/PID/launch date/window numbers and numeric
CG dictionaries. Engine integration simulates AX element/registry UUID replacement with
fake handles, covering topology return without observer restart and a second observer.
No test invokes the real SystemWindowMetadata.read, real AX, or the user's windows.
A separate read-only numeric runtime probe is recorded in the verification journal;
it is not a compatibility or restore test.

Space map fixtures (`SpaceMapTests`, `SpaceSourceTests`) follow the shape of the private
display-Spaces array: a display identifier (a repeated-digit UUID or `Main`), a current
Space, and Spaces with an id, a repeated-digit UUID (or empty) and a type. Ids are invented.
A fake `name` field is deliberate input to prove the parser never copies it. The SkyLight
adapter is tested with fake C functions behind its injectable lookup, and the crash guard
with a fake marker store; no test calls the real SkyLight or writes the real marker file.

The restore rule and the stored evidence use the same kind of fixture.
`SpaceRestorePolicyTests` is the truth table of the rule, with one "wait" row and every
"restore as today" row. `SpaceEvidenceTests` covers the optional profile keys (an old file
loads and encodes back without them, `schemaVersion` stays 1), the boot-time trust, and the
learning rules (an unknown reading keeps stored evidence; an evidence-only change is one
update). `SpaceRestoreRuleTests` drives Engine with a scripted source, a stub registry,
two fake displays and stub Accessibility: a window on a hidden desktop of the other display
is deferred, reported, kept in its saved row and restored when its desktop is shown; capture
does not start a restore loop; ten kinds of missing or doubtful reading take today's path;
evidence is stored with the frame, kept on an unknown read, not stored from an unstable read,
and treated as history after a simulated restart of the Mac. The boot time is injected. These
tests write frames only to a stub; no test restores a real window.

The search for windows on desktops never shown is tested with fakes only. `HiddenWindowDiscoveryTests`
(HarborCore) uses fake elements with invented window numbers and a clock that moves by a fixed
step, for the search (including starting from an element id and the order of reads), its limits, the
resume cursors and the trace lines.
`HiddenWindowRegistryTests` makes a fake probe that turns invented process ids into distinct
stand-in elements: only wanted processes are searched, resumed from a cursor across scans without
trying an id twice, restarted on a new number, forgotten on exit or relaunch, finished when every
number is found, and held to the slice budgets of a scan; one identity for a later public element (equal or matched by
number), and forgetting. `HiddenDiscoveryScanTests` drives Engine with the stub registry: which
numbers are asked, a found window joining the scan and counting as hidden, the one forced search
after settle, and the switch, a missing symbol and missing Space reads leaving the profile bytes
unchanged. The real remote-token call is never made in a test.
