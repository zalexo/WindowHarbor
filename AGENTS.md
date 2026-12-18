# WindowHarbor

Read `docs/architecture/high-level-design.md`, `docs/architecture/architectural-design.md`, `docs/README.md`, and `docs/limits.md` before significant changes. The source repository also holds maintainer journals that are not published — the decision journal, the verification log, research notes and plans in the `maintainer` folder under `docs/`; when they are present, read the ones that concern your change and keep them current.
Keep `docs/architecture/high-level-design.md` and `docs/architecture/architectural-design.md` (the canonical English High-Level Design and Architectural Design documents) and the other documents in `docs/` in sync with code: whenever `Sources/HarborCore/*` or `Sources/WindowHarbor/*` changes, update `docs/architecture/high-level-design.md` and/or `docs/architecture/architectural-design.md` in the same change/commit (local pre-commit hook available via `scripts/install-hooks.sh`). The `.cursor/` directory is local and ignored by Git. The promotional website is maintained outside this repository (the local `site/` folder is ignored). Do not add promotional website links to the app or repository documentation. The maintainer's later explicit choice of an appcast URL on the existing site is a technical update-delivery exception: preserve that URL and the cross-repository publication plan recorded in the maintainer's update plans (source repository only); it does not enable runtime networking or deployment. Label implementation, experiments, and plans separately.
Record decisions and compatibility evidence with primary-source links. Never describe fullscreen,
Spaces, or cross-relaunch matching as solved without a verified implementation.

Swift + AppKit, macOS 14+, Swift Package Manager. Run `scripts/test.sh` and
`scripts/build-app.sh` for changes affecting the shipped app. Avoid third-party dependencies
unless there is a concrete benefit. AX IPC belongs off the main thread. Notice window changes
quickly from existing notifications; do not add a main-thread full scan, a concurrent AX queue,
timeout 0, or a second polling loop. Keep profile IO, backup, and trace logging off that
serial AX queue and off the main thread so a slow write cannot delay the next observation.
Never overwrite a
known-good profile during topology changes, failed reads, or self-generated restore events.
Private WindowServer and AX calls are allowed only to read, only while SIP stays
enabled, and only behind a run-time symbol lookup that turns the feature off when a
symbol is missing (see the maintainer's decision journal). Never disable or weaken SIP,
inject code into other processes, or move windows and Spaces through private calls.
Do not automatically enable login items.
Do not run restore against the user's real windows as an automated test.

Use a live element registry for window identity. PID, CGWindowID, title, AXIdentifier,
screen enumeration order, and display name alone are not durable identities.
Do not log or persist raw window titles, document URLs, screenshots, or document contents.
All profile storage is local. Do not add telemetry or network services without user direction.

Source is published to the public repository only with `scripts/publish.sh`; follow
[the publishing section of docs/releases.md](docs/releases.md#publish-the-source-to-the-public-repository).
Publish only when the maintainer asks, run `--dry-run` first, and never push to the
public remote by other means. Never write the private source repository's name in a
tracked file. Change `.publish-exclude` only by the maintainer's decision. Write new
documentation in English: simple, beautiful and calm. Use sentence case for
headings and titles (capitalize only the first word and proper nouns, never
Title Case).
