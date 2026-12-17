#!/bin/zsh
# Isolated Debug packaging/load check. Does not launch WindowHarbor or an updater.
set -euo pipefail
repo_dir="${0:A:h:h}"
cd "$repo_dir"
unset WINDOWHARBOR_SPARKLE_DEBUG

swift build --manifest-cache none -c debug --product SparklePackagingProbe
binary_dir="$(swift build --manifest-cache none -c debug --show-bin-path)"
probe_binary="$binary_dir/SparklePackagingProbe"
probe_arch="$(/usr/bin/lipo -archs "$probe_binary")"
case "$probe_arch" in
    arm64|x86_64) ;;
    *) echo "Expected one probe architecture, got: $probe_arch" >&2; exit 1 ;;
esac

# Read the downloaded XCFramework's metadata, rather than assuming its slice name.
framework_source="$(python3 "$repo_dir/scripts/sparkle-artifact.py" "$repo_dir" "$repo_dir/.build" "$probe_arch")"

mkdir -p "$repo_dir/dist"
staging_dir="$(mktemp -d "$repo_dir/dist/.sparkle-probe.XXXXXX")"
trap 'rm -rf "$staging_dir"' EXIT
app_dir="$staging_dir/SparklePackagingProbe.app"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Frameworks" "$app_dir/Contents/Resources"
cp "$probe_binary" "$app_dir/Contents/MacOS/SparklePackagingProbe"
/usr/bin/ditto "$framework_source" "$app_dir/Contents/Frameworks/Sparkle.framework"
cp "$repo_dir/.build/artifacts/sparkle/Sparkle/LICENSE" "$app_dir/Contents/Resources/Sparkle-LICENSE.txt"
python3 - "$app_dir/Contents/Info.plist" <<'PY'
import plistlib
import sys
with open(sys.argv[1], 'wb') as output:
    plistlib.dump({
        'CFBundleExecutable': 'SparklePackagingProbe',
        'CFBundleIdentifier': 'info.mind-tech.mac.windowharbor.sparkle-packaging-probe',
        'CFBundleName': 'SparklePackagingProbe',
        'CFBundlePackageType': 'APPL',
        'CFBundleShortVersionString': '0.1.0',
        'CFBundleVersion': '1',
        'LSMinimumSystemVersion': '14.0',
        'LSUIElement': True,
    }, output)
PY

# Only the temporary Debug host gets this entitlement. Preserve upstream nested
# signatures; a future distribution path must sign nested code with the chosen ID.
/usr/bin/codesign --verify --deep --strict "$app_dir/Contents/Frameworks/Sparkle.framework"
/usr/bin/codesign --force --options runtime --sign - \
    --entitlements "$repo_dir/Resources/Sparkle-Debug.entitlements" "$app_dir"
/usr/bin/codesign --verify --deep --strict "$app_dir"

# Test a ZIP round-trip too: framework symlinks and executable bits must survive.
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$app_dir" "$staging_dir/probe.zip"
/usr/bin/unzip -tq "$staging_dir/probe.zip"
mkdir "$staging_dir/extracted"
/usr/bin/ditto -x -k "$staging_dir/probe.zip" "$staging_dir/extracted"
extracted_app="$staging_dir/extracted/SparklePackagingProbe.app"
/usr/bin/codesign --verify --deep --strict "$extracted_app"

# Run with a clean dyld search environment so success requires the embedded copy.
env -u DYLD_FRAMEWORK_PATH -u DYLD_FALLBACK_FRAMEWORK_PATH -u DYLD_LIBRARY_PATH \
    -u DYLD_FALLBACK_LIBRARY_PATH -u DYLD_INSERT_LIBRARIES \
    "$extracted_app/Contents/MacOS/SparklePackagingProbe" \
    --expect-framework "$extracted_app/Contents/Frameworks/Sparkle.framework"
echo "Debug probe loaded the embedded Sparkle framework after ZIP extraction ($probe_arch)."
