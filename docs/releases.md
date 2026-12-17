# Test releases, versioning and future distribution

Updated 17 December 2026. **The source is public.** The maintainer requests an
Apple Silicon test build in GitHub Actions, reviews the draft and decides when to
publish it as a prerelease. Anyone can download a published prerelease.

The ordinary build has no updater. The experimental Debug Beta includes Sparkle
for manual updates. Signing an update archive and testing a real WindowHarbor
upgrade are separate steps. Developer ID, notarization and Intel releases remain
deferred. The [manual compatibility matrix](limits.md) is still open.

## Publish the source to the public repository

The [first public snapshot](https://github.com/zalexo/WindowHarbor/commit/e13a99148c0576bc86eb84c447be50635740127a)
went live on 17 December 2026. Its [macOS CI run](https://github.com/zalexo/WindowHarbor/actions/runs/50135885366)
passed. This section describes how the maintainer publishes subsequent snapshots.

WindowHarbor is developed in a private source repository. The public repository
receives one commit per publication. That commit holds the files of the source `main`
branch at that moment, except the paths the maintainer keeps private, so the working
history stays private. Every public commit ends with a trailer that names the source
commit it was made from:

```text
Source-commit: <source commit SHA>
```

A publication is not an application release. `scripts/publish.sh` creates no tag and
no GitHub Release. Versions, tags and downloadable archives come only from the
[release workflow](#prepare-a-test-release-on-github), which runs afterwards in the
public repository.

### Paths that stay private

The file `.publish-exclude` in the repository root lists the paths that are never
published: one file or folder per line, relative to the root, with `#` for comments.
The list itself is not published either. The script reads it from the commit being
published, not from the working directory.

The script refuses to run when the list is missing from `main`: a deleted or renamed
list would publish everything it used to keep private. A list with no entries is
fine and excludes nothing. An entry that does not exist in `main` also stops the
script, because a misspelled entry would publish the very file it was meant to keep
private.

A published Markdown or HTML file must not link to an excluded path; the script stops
and names each such link. A plain mention of an excluded path gives only a warning,
since a short path can also be an ordinary word. Read those warnings: a link written
in an unusual form can show up only there.

### One-time setup

In a clone of the private source repository, where `origin` is the source repository:

```sh
git remote add public https://github.com/zalexo/WindowHarbor.git
git config publish.name "<name shown on public commits>"
git config publish.email "<ID+username>@users.noreply.github.com"
```

Public commits use this identity as author and committer, so the maintainer's
everyday Git address does not appear in the public repository. The script accepts
only a GitHub noreply address. GitHub shows yours under **Settings → Emails**; see
[setting your commit email address](https://docs.github.com/en/account-and-profile/setting-up-and-managing-your-personal-account-on-github/managing-email-preferences/setting-your-commit-email-address).

The public repository allows squash merges only. Issues and Discussions are enabled.

### Publish

Commit everything to `main` and push it to `origin`. Then check first and publish
second:

```sh
scripts/publish.sh --dry-run
scripts/publish.sh "What changed for readers of the public repository"
```

The dry run pushes nothing. It lists every problem it finds, the excluded paths, the
files that would change and the source commits since the last publication.

The script publishes the tree of `main`, not the working directory. It does not switch
branches and does not touch your files or the index. It pushes without force, so it
cannot overwrite commits in the public repository.

The script stops when:

- there are uncommitted or untracked files;
- `main` differs from `origin/main`;
- the public repository has commits that the script did not publish, such as merged
  pull requests;
- the private repository's name appears in a published file, in a file name or in the
  publication message;
- a credential-like file would be published: `.env`, `.netrc`, an SSH private key,
  `.pem`, `.key`, `.p12`, `.pfx`, `.p8`, `.jks`, a keychain or a provisioning profile;
- `.publish-exclude` is missing or has an entry that is not in `main`, or a published
  Markdown or HTML file links to an excluded path;
- the publication identity is missing or is not a GitHub noreply address.

It exits without publishing when the public repository already matches what would be
published. A dry run with any reported problem exits with a nonzero status.

After a successful push, the script records the public commit in the local Git ref
`refs/windowharbor/last-published`. This receipt tells the script's own publications
apart from other public commits; a `Source-commit` trailer alone is not trusted. The
receipt stays in this clone and is not pushed. If the receipt cannot be written after
a successful push, the script prints the command that records it. In a fresh clone,
or if the receipt is lost, existing public commits need the review and `--ported`
confirmation described below.

`Tests/ReleaseTools/test_publish.py` covers these checks. It works in temporary local
repositories and never contacts GitHub. CI runs it with the other release tool tests:

```sh
python3 -m unittest discover -s Tests/ReleaseTools -p 'test_*.py'
```

### Port changes made in the public repository

Pull requests are welcome in the public repository. With squash merging, each merged
pull request is one commit on `public/main`. Bring those commits into `main` before
the next publication; otherwise the publication would revert them:

```sh
git fetch public
git log --reverse --oneline refs/windowharbor/last-published..public/main
git cherry-pick -x <commit>...
git push origin main
scripts/publish.sh --dry-run --ported
scripts/publish.sh --ported "Publication message"
```

List the commits oldest first. `-x` records the public commit in the source commit
message, and the contributor stays the author. Without the receipt, as in a fresh
clone, use the list that the script reports and port only the commits that are not in
`main` yet. `--ported` confirms that those commits are now in `main`; the script
cannot check this itself.

### Rules for agents

- Publish only when the maintainer asks. A publication is public and cannot be taken
  back.
- Run `--dry-run` first and show the result to the maintainer, warnings included.
- Never push to the `public` remote in any other way, and never force-push to it.
- Use `--ported` only after the reported commits are in `main`.
- Change `.publish-exclude` only by the maintainer's decision.

## Private test releases from the maintainer's Mac

Use this path to try changes on your own Macs before a public release. Commit
your changes on `main` and push to the private `origin`. Sign in to GitHub CLI
with permission to create private releases and dispatch the public release
workflow. Only people with access to the private repository can download the ZIP.

```sh
scripts/release-private.sh --dry-run 0.2.6-beta.1
scripts/release-private.sh 0.2.6-beta.1
```

Choose a fresh version for each release, for example `0.2.6-beta.2` for the
second test. A beta suffix here still builds the ordinary app without Sparkle.

Both commands require a clean checkout at `origin/main` and a private origin.
They run the release tool tests and `scripts/test.sh`, check both release histories,
build the ad-hoc arm64 app on this Mac and verify the ZIP without launching it.

- **Dry run.** The script estimates the next number. It writes nothing to GitHub.
  A later run may get a different number. Keep this local ZIP out of distribution.
- **Private release.** The script [reserves a number](#shared-build-counter)
  before building and rechecks both histories before upload. It creates a
  prerelease in the private repository with the ZIP, `release-manifest.json`,
  `SHA256SUMS.txt` and release notes. The reservation is visible in public Actions.
  The private version, source commit and files stay private.

### Install a private test release

1. Open the release page in a browser signed in to a GitHub account that can see the
   private repository. To an account without access, GitHub answers "404". If the
   browser on that Mac is signed in to another account, use a separate browser profile
   or a private window and sign in there.
2. Download `WindowHarbor-<version>-arm64.zip`. To compare it with `SHA256SUMS.txt`, run
   `shasum -a 256` on the downloaded file.
3. Quit WindowHarbor from its menu, open the ZIP and move `WindowHarbor.app` into
   Applications, replacing the old copy.
4. Open it. The app is not notarized, so macOS blocks it the first time. Since macOS 15,
   Control-click and Open no longer get past this: open **System Settings → Privacy &
   Security** and choose **Open Anyway**.
   [Apple: updates to runtime protection in macOS Sequoia](https://developer.apple.com/news/?id=saqachfa),
   [Apple: open a Mac app from an unknown developer](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unknown-developer-mh40616/mac).
5. Every build carries a new ad-hoc signature, so macOS treats it as a new app for
   Accessibility. Under **Privacy & Security → Accessibility**, remove the old
   WindowHarbor entry, add the new app and turn it on. A stable signing certificate
   would keep the permission across builds; it is not used for now.

The experimental updater needs publicly accessible downloads. These private
builds have no updater.

## Prepare a test release on GitHub

GitHub Actions builds releases only in the public repository because testers and the update feed need
publicly downloadable assets, and the commit stamped into the app must be one anyone
can inspect. In a private repository the workflow stops at its first step, which
reads the repository's visibility from the GitHub API. So first
[publish the source](#publish-the-source-to-the-public-repository) that the release
should be built from; the [release workflow](../.github/workflows/release.yml) itself
arrives in the public repository the same way.
No custom credentials or Apple Developer membership are needed for this stage.

1. Open [Actions → Prepare test release](https://github.com/zalexo/WindowHarbor/actions/workflows/release.yml)
   and choose **Run workflow**.
2. Select **main**, leave **Reserve a number only** unchecked and enter the
   version without a `v` prefix. For an ordinary
   build such as `0.2.5`, **clear the Experimental Sparkle Beta checkbox**.
   For the experimental Debug build, leave the box checked (the default) and
   enter a beta version such as `0.3.0-beta.1`. Both modes prepare a draft
   prerelease from the exact public commit selected at dispatch. Other branches
   are skipped.
3. GitHub checks version/build uniqueness, runs `scripts/test.sh`, and builds on
   native Apple Silicon `macos-15` with Xcode 16.4. An architecture other than
   `arm64` fails the job. There is no Intel release job.
4. After app/archive verification, GitHub prepares the ZIP, `SHA256SUMS.txt`,
   `release-manifest.json` and release notes. A separate job with `contents: write`
   creates the draft; the build has read-only repository access.
5. Review the draft under **Releases**. Nothing is published automatically. For a
   Sparkle Beta, download the exact ZIP and sign it locally with the existing Sparkle
   account before publishing a feed entry. The workflow does not have the private
   key: its manifest records `sparkle_archive_signature: pending`. An unsigned ZIP
   must not be advertised for installation through the appcast.

Drafts are visible to people with **write access** to the repository; they are not
private download links for arbitrary testers. Download the ZIP yourself and share it
explicitly, or give collaborators appropriate access. Actions also retains the files
for seven days. Publishing a prerelease in a public repository makes its assets
public: the prerelease flag is not access control.
[GitHub release management](https://docs.github.com/en/repositories/releasing-projects-on-github/managing-releases-in-a-repository)
and [draft visibility](https://docs.github.com/en/repositories/releasing-projects-on-github/viewing-your-repositorys-releases-and-tags).

The public workflow uses only `GITHUB_TOKEN`. The workflow explicitly ad-hoc signs, never requests
Accessibility and never launches the app or restores windows. Source SHA and toolchain
are recorded; the hosted image can still change. Configuring a workflow does not prove
its first hosted run; the maintainer records actual results in a verification log kept
in a private source repository.

## Version and build identity

| Field | Example | Rule |
| --- | --- | --- |
| Entered version | `0.2.0-beta.1` | `X.Y.Z` or `X.Y.Z-beta.N`; no leading zeroes; positive beta N |
| GitHub tag | `v0.2.0-beta.1` | One version identifies one release; existing tags/releases are never overwritten |
| `CFBundleShortVersionString` | `0.2.0` | Three numeric parts, without beta suffix |
| `CFBundleVersion` | `42` | Automatic increasing number for the whole release |
| `WindowHarborReleaseVersion` | `0.2.0-beta.1` | Full version including beta label |
| `WindowHarborGitCommit` | Full 40-character SHA | Exact source commit, also in the manifest |
| Bundle ID / chosen Sparkle key account | `info.mind-tech.mac.windowharbor` | Permanent app identity and matching account naming convention |
| ZIP | `WindowHarbor-0.2.0-beta.1-arm64.zip` | User version and architecture; build/signing status remain in the app, manifest and release notes |

Choose the user version intentionally: patch for fixes, minor for the next feature
set, and 1.0 only when a stable release is intended and accepted. CI does not infer
product changes from commit messages or release on every main push.

### Shared build counter

The public [Prepare test release workflow](../.github/workflows/release.yml)
assigns numbers for both repositories. Each new run consumes one number.
GitHub [assigns a run number per workflow](https://docs.github.com/en/actions/reference/workflows-and-actions/variables#default-environment-variables).
Both paths add 9 to that number. Build 1 is local, early tests used 2 through 5
and the first private releases used 6 through 9. The [first public run](https://github.com/zalexo/WindowHarbor/actions/runs/50138868476)
prepared the 0.2.5 draft as build 10.

| Example sequence | Workflow run | Build |
| --- | ---: | ---: |
| Public 0.2.5 draft | 1 | 10 |
| Private 0.2.6-beta.1 | 2 | 11 |
| Private 0.2.6-beta.2 | 3 | 12 |
| Private 0.2.6-beta.3 | 4 | 13 |
| Public 0.2.6 draft | 5 | 14 |

For a private release the Mac sends a [workflow dispatch](https://docs.github.com/en/rest/actions/workflows#create-a-workflow-dispatch-event)
with fixed inputs on public `main`. The **Reserve build number** run skips both
jobs. Its actor, time and run number are public. There is no public build,
artifact, tag or release. The Mac reads the exact run ID returned by GitHub,
so simultaneous requests get distinct numbers in dispatch order. The public
workflow never reads the private repository and needs no extra secret.

Publish the updated workflow before the first reservation. Use the current
scripts on every Mac. An older private script only knows its own history.
If dispatch or lookup fails, check Actions before starting again. A failed or
cancelled run can leave a gap. A rerun keeps its number and the workflow
rejects a retry after a newer run. A draft or release already using the version
still blocks it. Keep all manifests. If the workflow ID changes, reconcile both
histories and migrate the ID and offset together in `scripts/prepare-release.py`.
The single-component build limit is 9999. Plan a migration before reaching it.

SHA identifies source; the ZIP checksum identifies bytes. A fresh build of the same
commit need not be byte-identical. The chosen permanent Bundle ID is
`info.mind-tech.mac.windowharbor`, using the maintainer's domain in reverse-DNS order.
It is also the account name for the Sparkle key; the account and Bundle ID remain
separate mechanisms. The profile schema version is independent; packaging never edits
user profiles. Local profiles still use `~/Library/Application Support/WindowHarbor`.

The identifier replaces the original development ID before the first Sparkle bootstrap
release. macOS may treat this as a new application for Accessibility and login-item
registration; those permissions/settings require controlled manual verification, not
automatic changes. It is not a transparent same-identity update from old-ID binaries.
No Keychain entries are renamed or generated by the configuration change. If a key
already exists under the old account, preserve it and handle account migration as a
separate explicit step before generating a replacement key.
Apple's format references: [user-visible version](https://developer.apple.com/documentation/bundleresources/information-property-list/cfbundleshortversionstring),
[build version](https://developer.apple.com/documentation/bundleresources/information-property-list/cfbundleversion).

## Local packaging and installation limits

Run `scripts/test.sh`, then `scripts/build-app.sh` with Swift tools 6.0+.
An installed Xcode app and the active command-line toolchain are separate: check
`xcode-select --print-path`. On the maintainer's Mac, Xcode 27.2 is installed at
`/Applications/Xcode.app`, while CLT remains selected. To use full Xcode for a single
command without changing the global selection, prefix that command with
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. This does not change the
separately pinned GitHub runner toolchain. See
[Apple's tool-selection guide](https://developer.apple.com/library/archive/technotes/tn2339/_index.html).

Without release metadata, the build keeps `Resources/Info.plist` defaults and creates
`dist/WindowHarbor.app` and `WindowHarbor-macOS-<actual-architecture>-development.zip`.
Local host-architecture packaging still recognizes x86_64; this is not an Intel
release commitment. Release automation supports only arm64.

To exercise release metadata locally, supply all three variables together:

```sh
RELEASE_VERSION=0.2.0-beta.1 BUILD_NUMBER=42 \
  SOURCE_COMMIT="$(git rev-parse HEAD)" EXPECTED_ARCH=arm64 \
  SIGNING_IDENTITY=- ./scripts/build-app.sh
```

Metadata is validated before compilation and stamped into a temporary plist; the
tracked template stays unchanged. A fresh staged bundle contains the executable,
plist, app icon and MIT notice. Signing and ZIP integrity checks finish before replacing the
previous local output. The app is never launched. `dist/` remains ignored.

These are **ad-hoc signed, not notarized development packages**. Downloaded copies
may be blocked by Gatekeeper; Accessibility permission continuity across rebuilds is
not guaranteed. A valid local code signature does not establish Developer ID trust
or notarization. Test installation/permissions deliberately in a controlled account.
Follow [Apple's manual opening guidance](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unknown-developer-mh40616/mac)
if appropriate. Do not strip quarantine as a distribution step. Building reviewed
source locally remains an option if a downloaded development build cannot be opened.

## Deferred: Developer ID and notarization

**Required before normal public app distribution; deliberately not configured now.**
The maintainer currently has no Apple Developer Program membership. This is a plan:

1. Enroll in the [Apple Developer Program](https://developer.apple.com/programs/enroll/).
2. Create a **Developer ID Application** certificate for a .app outside the Mac App
   Store and securely retain its private key. Developer ID Installer is for installer
   packages and is not needed for this ZIP.
   [Apple's certificate instructions](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/).
3. Configure GitHub Secrets for signing/notarization and a temporary CI keychain with
   cleanup. Never commit private keys/passwords. No such secrets are configured now.
   [GitHub certificate import example](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications).
4. Sign with hardened runtime and secure timestamp; submit a ZIP using
   `xcrun notarytool submit … --wait`; inspect failures; staple the ticket to the
   accepted .app using `xcrun stapler staple`; then recreate the final ZIP.
   A ZIP itself cannot be stapled. Follow Apple's
   [notarization overview](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
   and [automated workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).
5. Verify signature, notarization/Gatekeeper acceptance and installation on another
   Mac. Test Accessibility permission across two signed versions; consistent ID and
   signing identity alone do not prove TCC continuity.

## Intel and updates

Intel releases are excluded because the maintainer cannot verify them. Revisit native
Intel CI plus controlled runtime acceptance when hardware is available. macOS 14 is
the declared minimum, not a tested whole-OS matrix.

The ordinary release has no updater; the opt-in Debug Beta embeds Sparkle for
manual checks and the explicit download/install/relaunch flow. Current implementation
and acceptance boundaries are recorded in the maintainer's private plan and
verification log. That plan covers prerequisites, framework packaging (including safe
internal symlinks), shutdown/profile-drain coordination, key/signing setup, feed
publication, beta policy, bootstrap installation and A/B tests. The maintainer selected public GitHub prerelease
assets and the permanent feed URL
`https://www.mind-tech.info/wh/updates/arm64/appcast.xml`. The feed source belongs in
`site/publish/wh/updates/arm64/appcast.xml` within the separate `zalexo/site` checkout;
its existing deployment publishes `publish/` through `zalexo/online`. On 14 November
2026 the maintainer authorized publishing an empty feed (site commit `9aacd98`);
both deployment stages succeeded and HTTPS returned 200, application/xml, matching
the committed XML with no release items. Automated feed transfer, release entries
and real WindowHarbor A → B acceptance remain separate steps. Developer
ID/notarization stay deferred.
[Sparkle setup](https://sparkle-project.org/documentation/),
[publishing signed updates](https://sparkle-project.org/documentation/publishing/).
The ordinary release does not check for updates. The opt-in Debug Beta starts a
check only on an explicit menu command, offers native Sparkle download/install, and
coordinates asynchronous termination before relaunch. No background checks, silent
installation or telemetry are enabled. The maintainer keeps actual results in the verification log.
The selected first implementation is manual update from the app menu:
check only after a click, then an explicit install/relaunch flow. Background checks,
automatic downloads/installation and permission prompts for enabling them are excluded
from this first stage.

The first build-only slice now pins Sparkle 2.10.1 for an isolated Debug loading probe.
Run `scripts/check-sparkle.sh` to verify embedded framework signatures, symlinks and a
ZIP round-trip without launching WindowHarbor or creating an updater/key. Local
Debug hosts disable Library Validation: an ad-hoc hardened-runtime host
without this entitlement failed to load Sparkle due to Team ID mismatch. Normal release
packaging explicitly builds only WindowHarbor and does not link/embed the framework or
apply the probe entitlement. Shipping integration remains a separate signing step.

For a local full WindowHarbor app with Sparkle, run `scripts/build-sparkle-debug-app.sh`.
It creates `dist/WindowHarbor-Beta.app` without paid membership or Apple
registration, using ad-hoc signing and a Debug-only entitlement. It embeds the supplied
public key/feed and explicitly disables automatic checks/downloads/install/profiling;
the controller is created lazily by Check for Updates. Update archives require EdDSA
verification before extraction. The Beta shares the normal Bundle ID and profile
directory: quit the other app before a manual launch and grant Accessibility if needed.
The script does not launch it; `Contents/MacOS/WindowHarbor --diagnose` is the read-only
loader check. A separate scratch directory, explicit manifest graph and cache disabling
keep this local mode out of ordinary release/test builds. A public-key format check
does not prove a real ZIP was signed with the matching private key.


### Versioned Sparkle Beta archives

To package the explicit experimental Debug Beta locally, supply the same three
release metadata fields as the ordinary builder, with a `-beta.N` version:

```sh
RELEASE_VERSION=0.2.0-beta.1 BUILD_NUMBER=42 \
  SOURCE_COMMIT="$(git rev-parse HEAD)" EXPECTED_ARCH=arm64 \
  ./scripts/build-sparkle-debug-app.sh
python3 scripts/prepare-release.py package \
  --version 0.2.0-beta.1 --build 42 --commit "$(git rev-parse HEAD)" \
  --artifact dist/WindowHarbor-0.2.0-beta.1-arm64.zip --output-dir dist --sparkle-beta
```

The ZIP contains **WindowHarbor-Beta.app**, displayed as **WindowHarbor Beta**.
The executable remains `Contents/MacOS/WindowHarbor`; Bundle ID and profile path do
not change. Version/build stamping preserves feed, public key, icon and manual-only
settings. The script verifies the embedded pinned framework and nested code before
signing the host, then verifies ZIP integrity before replacing local outputs. It
never launches WindowHarbor or accesses a signing key. This is a Debug build with
an explicit Library Validation exception, not a Developer ID distribution build.

`--sparkle-beta` is required to validate that archive. It accepts only the Beta root,
manual-only defaults, source-configured feed/key/icon, pinned framework version and
the nine exact framework-version symlinks from Sparkle 2.10.1. Arbitrary links,
absolute/escaping targets, noncanonical paths and special files are refused before
extraction. The extracted candidate must pass deep/strict code-signature checks,
arm64/macOS-14 deployment-target checks, and explicit Debug entitlement/link checks.
Without this option, the ordinary archive keeps its existing no-symlink policy and
uses `WindowHarbor.app`. The manifest distinguishes `experimental-beta`, updater
presence and a pending Sparkle archive signature from ordinary development packages.

### Sign the exact Beta ZIP before publishing an update

The GitHub workflow prepares a **draft** and does not read, export or receive the
maintainer's Sparkle private key. To sign the downloaded, unmodified candidate
locally, the maintainer can use the already configured account:

```sh
.build/artifacts/sparkle/Sparkle/bin/sign_update \
  --account info.mind-tech.mac.windowharbor \
  dist/WindowHarbor-0.2.0-beta.1-arm64.zip
```

This operation is a separate maintainer step; the command above is documentation,
not an action performed during packaging. It emits public signature/length metadata
for that exact ZIP. Keep private key material in Keychain; do not paste it into a
chat or commit it. A later CI signing step would require an explicitly configured
secret and cleanup, which are not configured here.

Only after verifying the signature and public prerelease asset accessibility should
a signed enclosure be added to the appcast in the **source site repository**, then
published through its regular deployment. Publishing the draft alone does not add a
feed item. Archives must not be rebuilt or replaced after their signature is used.
The EdDSA signature authenticates update bytes; Developer ID/notarization and the
first downloaded bootstrap's Gatekeeper behavior remain separate concerns.
[Official publishing instructions](https://sparkle-project.org/documentation/publishing/).

For an isolated upstream installation proof, `scripts/check-sparkle-update.sh` builds
and updates two toy apps using an ephemeral key and loopback feed. It does not use
WindowHarbor's AX/profile logic or signing key. That proof is not acceptance of the
real app's shutdown, profile preservation or Accessibility continuity.
