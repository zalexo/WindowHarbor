#!/bin/zsh
# Build a test release on this Mac and attach it to a prerelease of the private source
# repository (the `origin` remote). Only people with access to that repository can download
# it. See "Private test releases" in docs/releases.md.
#
#   scripts/release-private.sh --dry-run 0.2.6-beta.1  # preview and build, no writes to GitHub
#   scripts/release-private.sh 0.2.6-beta.1            # reserve a number, build and release privately
#
# The app is ad-hoc signed, as every local build. It is never launched here.
set -euo pipefail
repo_dir="${0:A:h:h}"
cd "$repo_dir"

dry_run=false
if [[ "${1:-}" == "--dry-run" ]]; then dry_run=true; shift; fi
if [[ $# -ne 1 ]]; then
    echo "Usage: scripts/release-private.sh [--dry-run] VERSION   (for example 0.2.1 or 0.3.0-beta.1)" >&2
    exit 2
fi
version="$1"

step() { print -r -- "$(date '+%H:%M:%S') $*"; }
fail() { print -r -- "Private release stopped: $*" >&2; exit 1; }

step "Checking the source"
[[ -z "$(git status --porcelain)" ]] || fail "commit or remove local changes first"
git fetch --quiet origin main
commit="$(git rev-parse HEAD)"
[[ "$commit" == "$(git rev-parse origin/main)" ]] || fail "this checkout is not at origin/main; push main or update it first"

origin_url="$(git remote get-url origin)"
repository="$(print -r -- "$origin_url" | sed -E 's#^(https://github\.com/|git@github\.com:)##; s#\.git$##')"
[[ "$repository" == */* && "$repository" != *:* && "$repository" != */*/* ]] \
    || fail "origin is not a GitHub repository"
visibility="$(gh api "repos/$repository" --jq .visibility)"
[[ "$visibility" == private ]] \
    || fail "origin is $visibility; public releases are prepared by the release workflow instead"

step "Running release tool tests"
python3 -m unittest discover -s Tests/ReleaseTools -p 'test_*.py'
step "Running the test suite"
./scripts/test.sh

allocation=(--repository "$repository" --version "$version" --commit "$commit")
if $dry_run; then
    step "Previewing the shared build number without reserving it"
else
    step "Reserving a build number through public Actions (no private metadata)"
    allocation+=(--reserve)
fi
build="$(python3 scripts/prepare-release.py private-build "${allocation[@]}")"
step "Version $version, build $build, source commit ${commit:0:12}"

step "Building the app"
archive="WindowHarbor-$version-arm64.zip"
RELEASE_VERSION="$version" BUILD_NUMBER="$build" SOURCE_COMMIT="$commit" \
    EXPECTED_ARCH=arm64 SIGNING_IDENTITY=- ./scripts/build-app.sh

step "Checking the archive and writing release files"
notes_dir="$(mktemp -d "$repo_dir/dist/.private-release.XXXXXX")"
trap 'rm -rf "$notes_dir"' EXIT
python3 scripts/prepare-release.py package --private-release \
    --version "$version" --build "$build" --commit "$commit" \
    --artifact "dist/$archive" --output-dir "$notes_dir"
cp "dist/$archive" "$notes_dir/"
(cd "$notes_dir" && shasum -a 256 -c SHA256SUMS.txt)

if $dry_run; then
    step "Dry run finished: nothing was sent to GitHub"
    exit 0
fi

step "Checking the release history again"
python3 scripts/prepare-release.py check --private-release --version "$version" --build "$build" \
    --commit "$commit" --repository "$repository"
step "Creating prerelease v$version"
(cd "$notes_dir" && gh release create "v$version" \
    --repo "$repository" --target "$commit" \
    --prerelease --latest=false \
    --title "WindowHarbor $version" \
    --notes-file release-notes.md \
    "$archive" release-manifest.json SHA256SUMS.txt)
step "Done: $(gh release view "v$version" --repo "$repository" --json url --jq .url)"
