#!/bin/bash
set -euo pipefail

source_dir="$(cd "$(dirname "$0")" && pwd)"
test_root="$(mktemp -d "${TMPDIR:-/tmp}/windowharbor-hooks.XXXXXX")"
trap 'rm -rf -- "$test_root"' EXIT

# All repositories, worktrees, identities and configuration below are disposable fixtures.
# Never inherit a caller's index/worktree/global hooks or change real user configuration.
while IFS= read -r variable; do unset "$variable"; done < <(git rev-parse --local-env-vars)
unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS SKIP_ARCH_DOC_CHECK GIT_AUTHOR_DATE GIT_COMMITTER_DATE
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$test_root/global.config"
export GIT_AUTHOR_NAME="Hook Fixture" GIT_COMMITTER_NAME="Hook Fixture"
export GIT_AUTHOR_EMAIL="fixture@example.invalid" GIT_COMMITTER_EMAIL="fixture@example.invalid"
: > "$GIT_CONFIG_GLOBAL"
cases=0

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { cases=$((cases + 1)); printf 'ok - %s\n' "$*"; }
new_repo() {
  local repo="$test_root/$1"
  git init -q -b fixture --template= "$repo"
  git -C "$repo" config user.name "Hook Fixture"
  git -C "$repo" config user.email "fixture@example.invalid"
  mkdir -p "$repo/scripts/hooks"
  cp "$source_dir/install-hooks.sh" "$repo/scripts/install-hooks.sh"
  cp "$source_dir/hooks/pre-commit" "$repo/scripts/hooks/pre-commit"
  git -C "$repo" add scripts
  git -C "$repo" commit -q --no-gpg-sign -m fixture
  printf '%s\n' "$repo"
}
hook_path() { git -C "$1" rev-parse --path-format=absolute --git-path hooks/pre-commit; }
install() { bash "$1/scripts/install-hooks.sh" > "$test_root/install.log" 2>&1; }
refuse() { if install "$1"; then fail "Installer unexpectedly accepted $1"; fi; }
matches_template() {
  local hook
  hook="$(hook_path "$1")"
  [[ -x "$hook" ]] || fail "Hook is not executable"
  cmp -s "$1/scripts/hooks/pre-commit" "$hook" || fail "Hook differs from template"
}

repo="$(new_repo 'normal checkout with spaces')"
(cd "$test_root"; install "$repo")
matches_template "$repo"
hook="$(hook_path "$repo")"
link "$hook" "$test_root/original-hook-inode"
install "$repo"
[[ "$hook" -ef "$test_root/original-hook-inode" ]] || fail "Repeat installation replaced the hook"
chmod 644 "$hook"
refuse "$repo"
[[ ! -x "$hook" ]] || fail "Installer re-enabled a disabled hook"
pass "normal checkout, another cwd, idempotence and preservation of a disabled hook"

repo="$(new_repo repository-env-target)"
foreign_repo="$(new_repo repository-env-caller)"
foreign_hook="$(hook_path "$foreign_repo")"
mkdir -p "$(dirname "$foreign_hook")"
printf '#!/bin/sh\nexit 29\n' > "$foreign_hook"
cp "$foreign_hook" "$test_root/env-hook.snapshot"
GIT_DIR="$foreign_repo/.git" GIT_WORK_TREE="$foreign_repo" GIT_INDEX_FILE="$foreign_repo/.git/index" \
  bash "$repo/scripts/install-hooks.sh" > "$test_root/env-install.log" 2>&1
matches_template "$repo"
cmp -s "$foreign_hook" "$test_root/env-hook.snapshot" || fail "Caller Git environment redirected installation"
pass "inherited repository/index variables cannot redirect installation to another checkout"

repo="$(new_repo foreign)"
hook="$(hook_path "$repo")"
mkdir -p "$(dirname "$hook")"
printf '#!/bin/sh\nexit 23\n' > "$hook"
chmod 644 "$hook"
cp "$hook" "$test_root/foreign.snapshot"
refuse "$repo"
cmp -s "$hook" "$test_root/foreign.snapshot" || fail "Foreign hook was modified"
[[ ! -x "$hook" ]] || fail "Foreign hook permissions changed"
pass "foreign hook bytes and permissions are preserved"

repo="$(new_repo publication-race)"
hook="$(hook_path "$repo")"
mkdir -p "$test_root/race-bin"
printf '#!/bin/sh\nexit 37\n' > "$test_root/raced-hook"
cat > "$test_root/race-bin/link" <<'EOF'
#!/bin/bash
set -euo pipefail
cp "$WH_RACE_PAYLOAD" "$2"
exec "$WH_REAL_LINK" "$@"
EOF
chmod +x "$test_root/race-bin/link"
real_link="$(command -v link)"
if WH_RACE_PAYLOAD="$test_root/raced-hook" WH_REAL_LINK="$real_link" PATH="$test_root/race-bin:$PATH" \
  bash "$repo/scripts/install-hooks.sh" > "$test_root/race.log" 2>&1; then
  fail "Installer ignored a hook appearing during publication"
fi
cmp -s "$hook" "$test_root/raced-hook" || fail "Hook created during installation was overwritten"
[[ ! -x "$hook" ]] || fail "Racing hook permissions changed"
for temporary in "$(dirname "$hook")"/.windowharbor-pre-commit.*; do
  [[ ! -e "$temporary" ]] || fail "Failed publication left a temporary hook"
done
pass "atomic publication preserves a hook that appears during installation"

repo="$(new_repo symlink)"
hook="$(hook_path "$repo")"
mkdir -p "$(dirname "$hook")"
ln -s "$repo/scripts/hooks/pre-commit" "$hook"
refuse "$repo"
[[ -L "$hook" ]] || fail "Symlink hook was replaced"
rm "$hook"
ln -s "$test_root/missing-target" "$hook"
refuse "$repo"
[[ -L "$hook" && ! -e "$hook" ]] || fail "Dangling symlink was replaced"
pass "existing and dangling symlink hooks are preserved"

repo="$(new_repo directory-hook)"
hook="$(hook_path "$repo")"
mkdir -p "$hook"
refuse "$repo"
[[ -d "$hook" ]] || fail "Directory hook was replaced"
for entry in "$hook"/* "$hook"/.[!.]*; do
  [[ ! -e "$entry" && ! -L "$entry" ]] || fail "Installer wrote into a hook directory"
done
pass "directory at the hook path is left untouched"

repo="$(new_repo relative-path)"
git -C "$repo" config core.hooksPath '.custom hooks'
install "$repo"
matches_template "$repo"
[[ "$(hook_path "$repo")" -ef "$repo/.custom hooks/pre-commit" ]] || fail "Relative hooksPath resolved incorrectly"
[[ "$(git -C "$repo" config --get core.hooksPath)" == '.custom hooks' ]] || fail "Installer changed hooksPath"
pass "repository-local relative hooksPath"

repo="$(new_repo absolute-path)"
git -C "$repo" config core.hooksPath "$test_root/absolute hooks"
install "$repo"
matches_template "$repo"
[[ "$(hook_path "$repo")" -ef "$test_root/absolute hooks/pre-commit" ]] || fail "Absolute hooksPath resolved incorrectly"
pass "repository-local absolute hooksPath"

repo="$(new_repo linked-main)"
worktree="$test_root/linked worktree"
git -C "$repo" worktree add -q --detach "$worktree"
[[ -f "$worktree/.git" ]] || fail "Fixture is not a linked worktree"
install "$worktree"
matches_template "$worktree"
[[ "$(hook_path "$repo")" == "$(hook_path "$worktree")" ]] || fail "Common hook path differs"
pass "linked worktree with a .git file and common hooks"

git -C "$repo" config extensions.worktreeConfig true
git -C "$worktree" config --worktree core.hooksPath '.worktree hooks'
install "$worktree"
matches_template "$worktree"
[[ "$(hook_path "$worktree")" -ef "$worktree/.worktree hooks/pre-commit" ]] || fail "Worktree hooksPath resolved incorrectly"
pass "worktree-scoped hooksPath"

repo="$(new_repo global-refusal)"
git config --file "$GIT_CONFIG_GLOBAL" core.hooksPath "$test_root/global hooks"
cp "$GIT_CONFIG_GLOBAL" "$test_root/global.snapshot"
refuse "$repo"
[[ ! -e "$test_root/global hooks/pre-commit" ]] || fail "Installer wrote a globally selected hook"
cmp -s "$GIT_CONFIG_GLOBAL" "$test_root/global.snapshot" || fail "Global configuration changed"
git -C "$repo" config core.hooksPath '.local override'
install "$repo"
matches_template "$repo"
: > "$GIT_CONFIG_GLOBAL"
pass "global hooksPath refusal and repository-local override"

repo="$(new_repo command-scope)"
if GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$test_root/command hooks" \
  bash "$repo/scripts/install-hooks.sh" > "$test_root/command.log" 2>&1; then
  fail "Installer accepted an inherited command-scoped hooksPath"
fi
[[ ! -e "$test_root/command hooks" ]] || fail "Command-scoped hook directory was created"
pass "inherited command-scoped hooksPath is left untouched"

repo="$(new_repo disabled)"
git -C "$repo" config core.hooksPath /dev/null
refuse "$repo"
[[ -c /dev/null ]] || fail "Disabled hooks path changed"
pass "disabled hooksPath is not overridden"

repo="$(new_repo staged-check)"
install "$repo"
hook="$(hook_path "$repo")"
mkdir -p "$repo/Sources/HarborCore"
printf '// fixture\n' > "$repo/Sources/HarborCore/Fixture.swift"
git -C "$repo" add Sources
if (cd "$repo"; "$hook") > "$test_root/check.log" 2>&1; then fail "Missing architecture update was accepted"; fi
(cd "$repo"; SKIP_ARCH_DOC_CHECK=1 "$hook")
mkdir -p "$repo/docs/architecture"
printf 'Fixture architecture\n' > "$repo/docs/architecture/high-level-design.md"
git -C "$repo" add docs/architecture/high-level-design.md
git -C "$repo" commit -q --no-gpg-sign -m 'source with architecture'
pass "installed hook rejects missing docs, allows explicit bypass and accepts matching docs in a real commit"

for temporary in "$repo/.git/hooks"/.windowharbor-pre-commit.*; do
  [[ ! -e "$temporary" ]] || fail "Installer left a temporary file"
done
printf 'Hook integration checks: %d passed.\n' "$cases"
