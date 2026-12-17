#!/bin/bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
# A caller such as another Git hook may export a different repository/index.
# Select this checkout by script location while retaining config scope for the policy below.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
repo_dir="$(git -C "$script_dir/.." rev-parse --show-toplevel)"
template="$script_dir/hooks/pre-commit"

# A repo-specific check must not be installed into a globally selected hooks directory.
if scoped_path="$(git -C "$repo_dir" config --show-scope --get core.hooksPath)"; then
  scope="${scoped_path%%$'\t'*}"
  case "$scope" in
    local|worktree) ;;
    *)
      printf '%s\n' "Refusing to install a repository-specific hook through $scope core.hooksPath." \
        "Use a repository-local hooks directory or integrate scripts/hooks/pre-commit into your existing hook." >&2
      exit 1
      ;;
  esac
else
  config_status=$?
  if [[ "$config_status" != 1 ]]; then
    printf '%s\n' "Could not read Git hooks configuration; nothing was installed." >&2
    exit "$config_status"
  fi
fi

# Git resolves common hooks in linked worktrees and configured relative/absolute paths.
hook_dir="$(git -C "$repo_dir" rev-parse --path-format=absolute --git-path hooks)"
if [[ "$hook_dir" != /* || "$hook_dir" == *$'\n'* ]]; then
  printf '%s\n' "Could not resolve an absolute hook path. Git with --path-format support and a single-line path are required." >&2
  exit 1
fi

# Resolve only the directory: canonicalizing the final component would follow an
# existing pre-commit symlink before we can refuse to alter it.
hook_path="$hook_dir/pre-commit"
if [[ -e "$hook_path" || -L "$hook_path" ]]; then
  if [[ -f "$hook_path" && ! -L "$hook_path" ]] && cmp -s "$template" "$hook_path"; then
    if [[ ! -x "$hook_path" ]]; then
      printf 'Identical hook is not executable and was left unchanged at %s\n' "$hook_path" >&2
      printf '%s\n' "Enable it explicitly if desired, then run the installer again." >&2
      exit 1
    fi
    printf 'Hook already installed at %s\n' "$hook_path"
    exit 0
  fi
  printf 'Existing hook left unchanged at %s\n' "$hook_path" >&2
  printf '%s\n' "Review and integrate scripts/hooks/pre-commit manually; this installer does not replace or chain other hooks." >&2
  exit 1
fi

if ! mkdir -p "$hook_dir"; then
  printf 'Could not create hook directory at %s; nothing was installed.\n' "$hook_dir" >&2
  exit 1
fi
# Publish a complete executable with link(1), which fails if the target appeared meanwhile.
# Unlike redirection/rename or ln's directory-target behavior, this never replaces a path.
temporary_hook="$(mktemp "$hook_dir/.windowharbor-pre-commit.XXXXXX")"
trap 'rm -f -- "$temporary_hook"' EXIT
cat "$template" > "$temporary_hook"
chmod 755 "$temporary_hook"
if ! link "$temporary_hook" "$hook_path"; then
  printf 'Could not install hook at %s; no existing hook was replaced.\n' "$hook_path" >&2
  exit 1
fi
printf 'Installed git pre-commit hook at %s\n' "$hook_path"
