#!/bin/zsh
# Local, isolated Sparkle A -> B install/relaunch proof; never launches WindowHarbor.
set -euo pipefail
repo_dir="${0:A:h:h}"
cd "$repo_dir"
exec python3 "$repo_dir/Tools/SparkleUpdateProbe/run.py"
