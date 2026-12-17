"""Print the resolved Sparkle framework path for a macOS build architecture."""

import json
import plistlib
import sys
from pathlib import Path

repo = Path(sys.argv[1])
scratch = Path(sys.argv[2])
arch = sys.argv[3]
root = scratch / "artifacts/sparkle/Sparkle/Sparkle.xcframework"
with (root / "Info.plist").open("rb") as source:
    info = plistlib.load(source)
slices = [entry for entry in info["AvailableLibraries"]
          if entry.get("SupportedPlatform") == "macos"
          and not entry.get("SupportedPlatformVariant")
          and arch in entry.get("SupportedArchitectures", [])]
if len(slices) != 1:
    raise SystemExit("Expected exactly one matching Sparkle macOS slice")
entry = slices[0]
framework = root / entry["LibraryIdentifier"] / entry["LibraryPath"]
framework.resolve().relative_to(root.resolve())
pins = json.loads((repo / "Package.resolved").read_text())["pins"]
pin = next(pin for pin in pins if pin["identity"] == "sparkle")
with (framework / "Resources/Info.plist").open("rb") as source:
    framework_info = plistlib.load(source)
if framework_info["CFBundleShortVersionString"] != pin["state"]["version"]:
    raise SystemExit("Sparkle framework and Package.resolved versions disagree")
print(framework)
