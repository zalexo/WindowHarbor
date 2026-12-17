# Contributing

Thank you for your interest in WindowHarbor. It is a small native macOS utility, and
small, focused changes are the easiest to review.

Write code comments, documentation and other public text in English.

## Build and test

You need macOS 14 or later and Swift tools 6.0 or later.

```sh
scripts/test.sh
scripts/build-app.sh
```

`scripts/test.sh` runs the hook checks and the Swift tests. `scripts/build-app.sh`
builds and verifies `dist/WindowHarbor.app` without launching it. Run both for any
change that affects the shipped app. If you change the release tools, also run:

```sh
python3 -m unittest discover -s Tests/ReleaseTools -p 'test_*.py'
```

## What every change should respect

The full engineering rules are in [AGENTS.md](AGENTS.md); they apply to people as
much as to AI agents. The most important ones:

- **Privacy.** Do not log or store window titles, document URLs, screenshots or
  document contents. Profiles stay on the user's Mac. No telemetry, no network
  services.
- **Real windows.** Automated tests never restore or move a user's real windows. Use
  the fakes and synthetic fixtures described in [Tests/README.md](Tests/README.md).
- **System boundaries.** Private WindowServer and Accessibility calls are allowed only
  to read, with SIP on, and behind a run-time symbol lookup; never to move windows or
  Spaces. No SIP changes, no login items enabled automatically. Accessibility calls
  stay off the main thread.
- **Honest claims.** Do not describe fullscreen, Spaces or matching across relaunches
  as solved without a verified implementation.
- **Design documents.** When a change in `Sources/` alters behavior or design, update
  `docs/architecture/` in the same change. `scripts/install-hooks.sh` installs an
  optional local check; it never replaces a hook you already have. For a change that does
  not touch behavior or design, commit with `SKIP_ARCH_DOC_CHECK=1`.

Only contribute what you can distribute under the repository's
[MIT License](LICENSE).

## Pull requests

Describe what you changed and how you tested it, including the macOS version. Keep
unrelated changes in separate pull requests.

## Releases

The maintainer develops in a private source repository and publishes here as single
commits. Pull requests merged here are carried into the source repository before the
next publication, so they are not lost. See [docs/releases.md](docs/releases.md).
