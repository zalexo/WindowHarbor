#!/bin/zsh
# Local full WindowHarbor app with Sparkle linked; no Apple membership required.
# Experimental Beta keeps Debug signing policy. Build/package but never launch it.
set -euo pipefail
repo_dir="${0:A:h:h}"
cd "$repo_dir"
scratch_dir="$repo_dir/.build/sparkle-debug-app"
mkdir -p "$repo_dir/dist"
staging_dir="$(mktemp -d "$repo_dir/dist/.sparkle-debug-app.XXXXXX")"
trap 'rm -rf "$staging_dir"' EXIT
plist_path="$staging_dir/Info.plist"
cp "$repo_dir/Resources/Info.plist" "$plist_path"
# The template and local development defaults are never modified in place.
if [[ -n "${RELEASE_VERSION:-}${BUILD_NUMBER:-}${SOURCE_COMMIT:-}" ]]; then
    : "${RELEASE_VERSION:?Set RELEASE_VERSION, BUILD_NUMBER and SOURCE_COMMIT together}"
    : "${BUILD_NUMBER:?Set RELEASE_VERSION, BUILD_NUMBER and SOURCE_COMMIT together}"
    : "${SOURCE_COMMIT:?Set RELEASE_VERSION, BUILD_NUMBER and SOURCE_COMMIT together}"
    [[ "$RELEASE_VERSION" == *-beta.* ]] || { echo "Sparkle Debug packages require X.Y.Z-beta.N" >&2; exit 1; }
    python3 "$repo_dir/scripts/prepare-release.py" stamp \
        --version "$RELEASE_VERSION" --build "$BUILD_NUMBER" --commit "$SOURCE_COMMIT" \
        --template "$plist_path" --output "$plist_path"
fi
export WINDOWHARBOR_SPARKLE_DEBUG=1
swift build --manifest-cache none --scratch-path "$scratch_dir" -c debug --product WindowHarbor
binary_dir="$(swift build --manifest-cache none --scratch-path "$scratch_dir" -c debug --show-bin-path)"
artifact_arch="$(/usr/bin/lipo -archs "$binary_dir/WindowHarbor")"
case "$artifact_arch" in
    arm64|x86_64) ;;
    *) echo "Expected one architecture, got: $artifact_arch" >&2; exit 1 ;;
esac
if [[ -n "${EXPECTED_ARCH:-}" && "$artifact_arch" != "$EXPECTED_ARCH" ]]; then
    echo "Expected $EXPECTED_ARCH, got: $artifact_arch" >&2
    exit 1
fi
framework_source="$(python3 "$repo_dir/scripts/sparkle-artifact.py" "$repo_dir" "$scratch_dir" "$artifact_arch")"
app_dir="$staging_dir/WindowHarbor-Beta.app"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Frameworks" "$app_dir/Contents/Resources"
cp "$binary_dir/WindowHarbor" "$app_dir/Contents/MacOS/WindowHarbor"
cp "$plist_path" "$app_dir/Contents/Info.plist"
cp "$repo_dir/LICENSE" "$app_dir/Contents/Resources/LICENSE.txt"
cp "$repo_dir/Resources/AppIcon.icns" "$app_dir/Contents/Resources/AppIcon.icns"
/usr/bin/ditto "$framework_source" "$app_dir/Contents/Frameworks/Sparkle.framework"
cp "${framework_source:h:h:h}/LICENSE" "$app_dir/Contents/Resources/Sparkle-LICENSE.txt"
python3 - "$app_dir/Contents/Info.plist" <<'PY'
import base64
import plistlib
import sys
path = sys.argv[1]
with open(path, 'rb') as source:
    info = plistlib.load(source)
if len(base64.b64decode(info['SUPublicEDKey'], validate=True)) != 32:
    raise SystemExit('Expected a 32-byte public key')
for key in ('SUEnableAutomaticChecks', 'SUAutomaticallyUpdate',
            'SUAllowsAutomaticUpdates', 'SUEnableSystemProfiling'):
    if info.get(key) is not False:
        raise SystemExit('Debug app requires manual-only configuration: ' + key)
if info.get('SUVerifyUpdateBeforeExtraction') is not True:
    raise SystemExit('Debug app requires archive verification before extraction')
info['CFBundleDisplayName'] = 'WindowHarbor Beta'
info['WindowHarborBuildFlavor'] = 'sparkle-debug'
with open(path, 'wb') as output:
    plistlib.dump(info, output, sort_keys=False)
PY
plutil -lint "$app_dir/Contents/Info.plist"
/usr/bin/codesign --verify --deep --strict "$app_dir/Contents/Frameworks/Sparkle.framework"
/usr/bin/codesign --force --options runtime --sign - \
    --entitlements "$repo_dir/Resources/Sparkle-Debug.entitlements" "$app_dir"
/usr/bin/codesign --verify --deep --strict "$app_dir"
# Use the app's own metadata, not a copied-framework presence check alone.
otool -L "$app_dir/Contents/MacOS/WindowHarbor" | /usr/bin/grep -q '@rpath/Sparkle.framework/'
# A versioned beta ZIP is still unsigned by Sparkle until the maintainer signs
# these exact bytes; packaging never accesses Keychain or exports private keys.
if [[ -n "${RELEASE_VERSION:-}" ]]; then
    archive_name="WindowHarbor-$RELEASE_VERSION-$artifact_arch.zip"
    /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$app_dir" "$staging_dir/$archive_name"
    /usr/bin/unzip -tq "$staging_dir/$archive_name"
fi
output_app="$repo_dir/dist/WindowHarbor-Beta.app"
if [[ -e "$output_app" ]]; then
    rm -rf "$output_app"
fi
mv "$app_dir" "$output_app"
echo "Built local Debug app: $output_app"
if [[ -n "${RELEASE_VERSION:-}" ]]; then
    mv -f "$staging_dir/$archive_name" "$repo_dir/dist/$archive_name"
    echo "Packaged experimental Beta: $repo_dir/dist/$archive_name"
    echo "Sparkle archive signing and feed publication are separate maintainer steps."
fi
echo "No updater check or app launch was performed. Quit the other WindowHarbor before a manual launch."
