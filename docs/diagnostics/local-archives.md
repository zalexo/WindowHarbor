# Local diagnostic archives

Updated 11 November 2026. **Status: implemented contents and rules for voluntary sharing.**
The archive contains identifiers and **is not anonymous**. There is no automatic redaction
or pseudonymization. WindowHarbor creates the ZIP locally when you choose
`Archive Diagnostic Logs…` and shows it in Finder. The app does not send it over the
network.

## What the ZIP contains

| File | What it includes |
| --- | --- |
| `trace.log`, and `trace.log.1` if it exists (a line that repeated while nothing changed is written once, and the next one of its kind ends with `repeated=N`) | The original lines: time, phases and results of operations, counts and error codes, app bundle IDs, a short session UUID for each window, display UUIDs and per-session counters |
| `topology-log.jsonl`, and `topology-log.jsonl.1` if it exists | Display UUIDs and runtime IDs, serial number, vendor and model, built-in, mirrored and primary flags, display geometry, mode, scale and rotation, other flags, notifications, timing, and sequence, epoch and drop counters |
| `diagnostics-summary.txt` | Time, OS version, Accessibility trust, Engine status, number and suitability of displays, environment keys with UUIDs and geometry, the result of reading profiles, and the number of placements |
| `README-PRIVACY.txt` | A list of the files actually included, and a note on privacy and sharing. It is present even in a ZIP without logs |

The fixed list of logs is defined in
[DiagnosticArchiver](../../Sources/HarborCore/DiagnosticArchive.swift). Only the contents
of regular files are taken. Directories, symlinks and FIFOs are rejected, not followed.
Original extended attributes, resource forks and ACLs are not carried over. Lines are
copied unchanged, so older or hand-edited logs need a separate check. The privacy note
inside the ZIP describes the contents; it does not clean them.

`profiles.json` is read for the summary, but its window records are not copied into the
ZIP. Backups, `.corrupt` and other recovery copies, lock files and unrelated files in the
folder are not selected. The archive does not collect the system unified log stream or
screenshots. The current AX adapter does not request window titles, document URLs or
document contents. This describes what the current code produces. It is not a guarantee
about the contents of older logs.

An AXIdentifier is an opaque string from a third-party app, and it can be sensitive. It
stays in the local profile for limited matching. The logging factories and the summary do
not export it as a field. Do not publish a profile or a backup as ordinary diagnostic
material, and do not assume that the AXIdentifier of any app cannot contain user data.
This is our policy for handling the field. It is not a guarantee from macOS about what the
field contains.

The ZIP is created in `~/Library/Application Support/WindowHarbor/`. The file has
permissions 0600 and the folder 0700. These limit file access. They are not encryption and
not anonymization. Archives are not deleted automatically, so the user deletes the ZIPs
that are no longer needed. Log rotation does not remove the contents of archives created
earlier.

## Sharing voluntarily

1. For a public issue, start with a description, the versions and the steps to reproduce.
   The ZIP is not a required attachment.
2. If you need to share diagnostic lines, unpack the ZIP and look through the files listed
   in its `README-PRIVACY.txt`. Choose the smallest fragment that relates to the failure.
3. In the copy you will share, remove sensitive values. If the link between events
   matters, replace the same bundle, display or environment identifier with the same
   placeholder each time. Also check serial numbers, times, geometry and any free text in
   older logs. Editing by hand like this does not guarantee anonymity.
4. Share only the chosen fragment. Do not attach the raw ZIP to a public issue on the
   assumption that it is anonymous. For a full archive, first agree on the recipient and a
   private channel, then decide for yourself what to send.

The app does not choose a channel and does not send messages for you. Setting up
[private system logs](README.md) is a separate manual research tool. It is not required
for creating this archive.

## Verification and limits

The maintainer's verification log, kept in a private source repository, records the result
of packing and unpacking synthetic fixtures: the exact set of files, the absence of
profile, backup, lock, recovery and unrelated files, the preservation of identifiers, the
inventory matching the files, the exclusion of extended attributes, and the rejection of
non-regular inputs. No real user logs or profiles were used. The privacy of diagnostic
archives is settled by an explicit policy and by the description inside the ZIP. Automatic
anonymization is not implemented.
