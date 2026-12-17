#!/bin/zsh
set -euo pipefail
repo_dir="${0:A:h:h}"
cd "$repo_dir"
unset WINDOWHARBOR_SPARKLE_DEBUG
mkdir -p "$repo_dir/dist"
staging_dir="$(mktemp -d "$repo_dir/dist/.build-app.XXXXXX")"
trap 'rm -rf "$staging_dir"' EXIT
plist_path="$staging_dir/Info.plist"
cp "$repo_dir/Resources/Info.plist" "$plist_path"
# Release metadata is stamped into a temporary copy, never the tracked template.
if [[ -n "${RELEASE_VERSION:-}${BUILD_NUMBER:-}${SOURCE_COMMIT:-}" ]]; then
    : "${RELEASE_VERSION:?Set RELEASE_VERSION, BUILD_NUMBER and SOURCE_COMMIT together}"
    : "${BUILD_NUMBER:?Set RELEASE_VERSION, BUILD_NUMBER and SOURCE_COMMIT together}"
    : "${SOURCE_COMMIT:?Set RELEASE_VERSION, BUILD_NUMBER and SOURCE_COMMIT together}"
    python3 "$repo_dir/scripts/prepare-release.py" stamp \
        --version "$RELEASE_VERSION" --build "$BUILD_NUMBER" --commit "$SOURCE_COMMIT" \
        --template "$plist_path" --output "$plist_path"
fi
swift build --manifest-cache none -c release --product WindowHarbor
binary_dir="$(swift build --manifest-cache none -c release --show-bin-path)"
artifact_arch="$(/usr/bin/lipo -archs "$binary_dir/WindowHarbor")"
case "$artifact_arch" in
    arm64|x86_64) ;;
    *) echo "Expected one build architecture, got: $artifact_arch" >&2; exit 1 ;;
esac
if [[ -n "${EXPECTED_ARCH:-}" && "$artifact_arch" != "$EXPECTED_ARCH" ]]; then
    echo "Expected $EXPECTED_ARCH, got: $artifact_arch" >&2
    exit 1
fi
app_dir="$staging_dir/WindowHarbor.app"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources"
cp "$binary_dir/WindowHarbor" "$app_dir/Contents/MacOS/WindowHarbor"
cp "$plist_path" "$app_dir/Contents/Info.plist"
cp "$repo_dir/LICENSE" "$app_dir/Contents/Resources/LICENSE.txt"
cp "$repo_dir/Resources/AppIcon.icns" "$app_dir/Contents/Resources/AppIcon.icns"
# System-wide private logging is a manual research tool, never an app resource.
rm -f "$repo_dir/dist/WindowHarbor-Extended-Logs.mobileconfig"
plutil -lint "$app_dir/Contents/Info.plist"
# Set SIGNING_IDENTITY to a Developer ID identity for a stable local TCC identity.
# The default ad-hoc signature is for local development, not public distribution.
codesign --force --options runtime --sign "${SIGNING_IDENTITY:--}" "$app_dir"
codesign --verify --strict "$app_dir"
# Remove the old ambiguous name; these are development builds, not public releases.
rm -f "$repo_dir/dist/WindowHarbor-macOS.zip"
archive_name="WindowHarbor-macOS-$artifact_arch-development.zip"
if [[ -n "${RELEASE_VERSION:-}" ]]; then
    archive_name="WindowHarbor-$RELEASE_VERSION-$artifact_arch.zip"
fi
# Archive the complete staged bundle before replacing the prior local output.
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$app_dir" "$staging_dir/$archive_name"
/usr/bin/unzip -tq "$staging_dir/$archive_name"
rm -rf "$repo_dir/dist/WindowHarbor.app"
mv "$app_dir" "$repo_dir/dist/WindowHarbor.app"
archive_path="$repo_dir/dist/$archive_name"
mv -f "$staging_dir/$archive_name" "$archive_path"
echo "Built: $repo_dir/dist/WindowHarbor.app"
echo "Packaged development build: $archive_path"
