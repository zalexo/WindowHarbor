#!/bin/zsh
set -euo pipefail
repo_dir="${0:A:h:h}"
cd "$repo_dir"
unset WINDOWHARBOR_SPARKLE_DEBUG
"$repo_dir/scripts/test-hooks.sh"
swift_bin="$(xcrun --find swift)"
macro_library="${swift_bin:h:h}/lib/swift/host/plugins/testing/libTestingMacros.dylib"
# Some Command Line Tools builds omit TestingMacros from the module-emission step.
# Resolve it from the active toolchain rather than hardcoding a machine-specific path.
if [[ -f "$macro_library" ]]; then
    swift test --manifest-cache none --disable-xctest -Xswiftc -load-plugin-library -Xswiftc "$macro_library" "$@"
else
    swift test --manifest-cache none --disable-xctest "$@"
fi
