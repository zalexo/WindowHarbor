#!/usr/bin/env bash
# Publishes the source repository's main branch to the public repository as one commit.
# Maintainer tool; the full process is described in docs/releases.md.
set -euo pipefail

SOURCE_REMOTE=origin
PUBLIC_REMOTE=public
BRANCH=main
TRAILER=Source-commit
# Paths listed in this file stay in the source repository. The list itself is not published.
EXCLUDE_LIST=.publish-exclude
# Local receipt, written only after this clone successfully publishes a snapshot.
PUBLISHED_REF=refs/windowharbor/last-published
# Public commits carry this identity instead of the maintainer's everyday Git identity.
IDENTITY_DOMAIN=users.noreply.github.com

usage() {
  cat <<'EOF'
Usage: scripts/publish.sh [--dry-run] [--ported] "Publication message"

Publishes the file tree of the source main branch to public/main as one commit.
Paths listed in .publish-exclude are left out. No tag or GitHub Release is
created: application releases are built separately in the public repository.

  --dry-run  Run every check and show what would be published. Pushes nothing.
  --ported   Confirm that commits made directly in the public repository
             are already ported into the source main branch.

See docs/releases.md.
EOF
}

die() { printf 'publish: %s\n' "$1" >&2; exit 1; }
warn() { printf 'publish: warning: %s\n' "$1" >&2; }

dry_run=false
ported=false
message=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry_run=true ;;
    --ported) ported=true ;;
    -h|--help) usage; exit 0 ;;
    -*) usage >&2; die "unknown option: $1" ;;
    *) [ -z "$message" ] || die "pass the publication message as one quoted argument"; message=$1 ;;
  esac
  shift
done
if [ -z "$message" ] && ! $dry_run; then usage >&2; exit 2; fi

# In a dry run, report every problem; otherwise stop at the first one.
problems=0
problem() {
  if $dry_run; then
    printf 'publish: problem: %s\n' "$1" >&2
    problems=$((problems + 1))
  else
    die "$1"
  fi
}

# Prints the repository name from a remote URL: the last part, without ".git".
repository_name() {
  local name=${1%/}
  name=${name%.git}
  name=${name##*/}
  printf '%s' "${name##*:}"
}

# Prints a path without "." and ".." parts; fails when it leaves the repository.
normalize_path() {
  local part result=""
  local -a parts=()
  IFS=/ read -r -a parts <<<"$1"
  for part in ${parts[@]+"${parts[@]}"}; do
    case "$part" in
      ''|.) ;;
      ..) [ -n "$result" ] || return 1
          case "$result" in */*) result=${result%/*} ;; *) result="" ;; esac ;;
      *) result=${result:+$result/}$part ;;
    esac
  done
  printf '%s' "$result"
}

# Decodes %HH sequences of a link target; anything else is kept as written.
percent_decode() {
  local rest=$1 out=""
  while [ -n "$rest" ]; do
    case "$rest" in
      %[0-9A-Fa-f][0-9A-Fa-f]*) out+=$(printf '%b' "\\x${rest:1:2}"); rest=${rest:3} ;;
      *) out+=${rest:0:1}; rest=${rest:1} ;;
    esac
  done
  printf '%s' "$out"
}

# True when the path is an excluded entry or lies inside one.
is_excluded() {
  local entry
  for entry in ${excluded[@]+"${excluded[@]}"}; do
    case "$1/" in "$entry/"*) return 0 ;; esac
  done
  return 1
}

cd "$(git rev-parse --show-toplevel)"

source_url=$(git remote get-url "$SOURCE_REMOTE" 2>/dev/null) \
  || die "remote '$SOURCE_REMOTE' (the private source repository) is not configured"
public_url=$(git remote get-url "$PUBLIC_REMOTE" 2>/dev/null) \
  || die "remote '$PUBLIC_REMOTE' (the public repository) is not configured; see docs/releases.md"
source_name=$(repository_name "$source_url")
public_name=$(repository_name "$public_url")
[ -n "$source_name" ] || die "cannot read the repository name from '$SOURCE_REMOTE' ($source_url)"
[ "$source_name" != "$public_name" ] \
  || die "'$SOURCE_REMOTE' and '$PUBLIC_REMOTE' have the same repository name; run this in the private source clone"

[ -z "$(git status --porcelain)" ] \
  || problem "uncommitted or untracked files found; commit or remove them so the publication matches $BRANCH"

git fetch --quiet "$SOURCE_REMOTE"
git fetch --quiet --prune --no-tags "$PUBLIC_REMOTE"

source_commit=$(git rev-parse --verify -q "$BRANCH^{commit}") || die "branch '$BRANCH' not found"
source_remote_commit=$(git rev-parse --verify -q "refs/remotes/$SOURCE_REMOTE/$BRANCH") \
  || die "'$SOURCE_REMOTE/$BRANCH' not found; push $BRANCH first"
[ "$source_commit" = "$source_remote_commit" ] \
  || problem "$BRANCH differs from $SOURCE_REMOTE/$BRANCH; push or pull it first"

# Build the published tree in a temporary index; the working directory and the real index stay untouched.
scratch=$(mktemp -d "${TMPDIR:-/tmp}/windowharbor-publish.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
with_index() { GIT_INDEX_FILE="$scratch/index" GIT_LITERAL_PATHSPECS=1 "$@"; }
in_source() { with_index git ls-files --error-unmatch -- "$1" >/dev/null 2>&1; }
with_index git read-tree "$source_commit"

# The exclusion list is read from the commit being published, not from the working directory.
excluded=()
if in_source "$EXCLUDE_LIST"; then
  exclude_text=$(git show "$source_commit:$EXCLUDE_LIST")
  while IFS= read -r entry || [ -n "$entry" ]; do
    entry=${entry%$'\r'}
    entry=${entry#"${entry%%[![:space:]]*}"}
    entry=${entry%"${entry##*[![:space:]]}"}
    case "$entry" in ''|'#'*) continue ;; esac
    entry=${entry%/}
    case "/$entry/" in
      //*|*/../*|*/./*|*//*)
        die "$EXCLUDE_LIST: '$entry' is not a plain path relative to the repository root" ;;
    esac
    if in_source "$entry"; then
      excluded+=("$entry")
    else
      # A misspelled entry would silently publish the file it was meant to keep private.
      problem "$EXCLUDE_LIST lists '$entry', which is not in $BRANCH; fix or remove the entry"
    fi
  done <<<"$exclude_text"
else
  # A deleted or renamed list would silently publish everything it used to keep private.
  problem "$EXCLUDE_LIST is not in $BRANCH; restore it (a list with no entries excludes nothing)"
fi

with_index git ls-files -z -- "$EXCLUDE_LIST" ${excluded[@]+"${excluded[@]}"} \
  | with_index git update-index -z --force-remove --stdin
tree=$(with_index git write-tree)
[ -n "$(git ls-tree --name-only "$tree" | head -n 1)" ] || die "every file is excluded; nothing would be published"

unchanged=false
if public_head=$(git rev-parse --verify -q "refs/remotes/$PUBLIC_REMOTE/$BRANCH"); then
  first=false
  if [ "$tree" = "$(git rev-parse "$public_head^{tree}")" ]; then
    unchanged=true
  fi
else
  first=true
  public_head=""
fi

last_published=""
if ! $first && ! $unchanged; then
  # A public commit message is not proof that this clone published the commit.
  last_published=$(git rev-parse --verify -q "$PUBLISHED_REF^{commit}" || true)
  if [ -n "$last_published" ] && ! git merge-base --is-ancestor "$last_published" "$public_head"; then
    last_published=""
  fi
  if [ -n "$last_published" ]; then
    foreign=$(git log --format='  %h %an: %s' "$last_published..$public_head")
  else
    foreign=$(git log --format='  %h %an: %s' "$public_head")
  fi
  if [ -n "$foreign" ]; then
    if $ported; then
      echo "publish: including commits made in the public repository, confirmed as ported:"
      echo "$foreign"
    else
      problem "$(printf '%s\n%s\n%s' \
        "$PUBLIC_REMOTE/$BRANCH has commits that this script did not publish:" "$foreign" \
        "Port them into $BRANCH, push, and rerun with --ported. See docs/releases.md.")"
    fi
  fi
fi

# Without -I a match in a binary file is reported too, as "Binary file ... matches".
if leaks=$(git grep -n -i -F -e "$source_name" "$tree" -- | sed "s/$tree://"); then
  problem "$(printf '%s\n%s' "the private repository name '$source_name' appears in published files:" "$leaks")"
fi
leaks=$(git ls-tree -r --name-only "$tree" | grep -i -F -e "$source_name" || true)
[ -z "$leaks" ] \
  || problem "$(printf '%s\n%s' "the private repository name '$source_name' appears in published file names:" "$leaks")"
if printf '%s' "$message" | grep -q -i -F -e "$source_name"; then
  problem "the private repository name '$source_name' appears in the publication message"
fi

secrets=$(git ls-tree -r --name-only "$tree" \
  | grep -i -E '(^|/)(\.env(\..*)?|\.netrc|id_(rsa|dsa|ecdsa|ed25519)|[^/]*\.(pem|key|p12|pfx|p8|jks|keychain|keychain-db|mobileprovision))$' \
  | grep -v -i -E '(^|/)\.env\.example$' || true)
[ -z "$secrets" ] || problem "$(printf '%s\n%s' "credential-like files are tracked:" "$secrets")"

if [ ${#excluded[@]} -gt 0 ]; then
  # A link in a published Markdown or HTML file must not lead to a file that stays private.
  dangling=""
  while IFS= read -r hit; do
    [ -n "$hit" ] || continue
    hit=${hit#"$tree:"}
    file=${hit%%:*}; hit=${hit#*:}
    line=${hit%%:*}; target=${hit#*:}
    case "$target" in
      ']('*)
        target=${target#']('}; target=${target%')'}
        target=${target#"${target%%[![:space:]]*}"}
        case "$target" in
          '<'*'>'*) target=${target#<}; target=${target%%>*} ;;
          *) target=${target%%[[:space:]]*} ;;
        esac ;;
      [hH][rR][eE][fF]=*|[sS][rR][cC]=*)
        target=${target#*=}; target=${target#[\"\']}; target=${target%[\"\']} ;;
      *)
        target=${target#*']:'}
        target=${target#"${target%%[![:space:]]*}"}
        target=${target#<}; target=${target%%>*}
        target=${target%%[[:space:]]*} ;;
    esac
    target=${target%%#*}; target=${target%%\?*}
    [ -n "$target" ] || continue
    [[ ! $target =~ ^[A-Za-z][A-Za-z0-9+.-]*: ]] || continue
    case "$target" in *%*) target=$(percent_decode "$target") ;; esac
    case "$target" in
      /*) resolved=$(normalize_path "$target") || continue ;;
      *) case "$file" in
           */*) resolved=$(normalize_path "${file%/*}/$target") || continue ;;
           *) resolved=$(normalize_path "$target") || continue ;;
         esac ;;
    esac
    if is_excluded "$resolved"; then
      dangling=$(printf '%s\n  %s:%s links to %s' "$dangling" "$file" "$line" "$resolved")
    fi
  done <<<"$(git grep -n -I -o -E \
    -e '\]\([^)]+\)' \
    -e '^[[:space:]>*+-]*\[[^]]+\]:[[:space:]]*[^[:space:]]+' \
    -e "([hH][rR][eE][fF]|[sS][rR][cC])=\"[^\"]+\"" \
    -e "([hH][rR][eE][fF]|[sS][rR][cC])='[^']+'" \
    "$tree" -- ':(icase)*.md' ':(icase)*.markdown' ':(icase)*.mdx' ':(icase)*.html' ':(icase)*.htm' || true)"
  [ -z "$dangling" ] \
    || problem "$(printf '%s%s' "published files link to excluded paths:" "$dangling")"

  # Plain-text mentions are only a hint: a short path can also be an ordinary word.
  for entry in "${excluded[@]}"; do
    if mentions=$(git grep -n -I -w -F -e "$entry" "$tree" -- | sed "s/^$tree:/  /"); then
      warn "$(printf '%s\n%s' "published files mention the excluded path '$entry':" "$mentions")"
    fi
  done
fi

publish_name=$(git config --get publish.name || true)
publish_email=$(git config --get publish.email || true)
if [ -z "$publish_name" ] || [ -z "$publish_email" ]; then
  problem "publish.name and publish.email are not configured; see the one-time setup in docs/releases.md"
else
  case "$publish_email" in
    *"@$IDENTITY_DOMAIN") ;;
    *) problem "publish.email must be a GitHub noreply address ending in @$IDENTITY_DOMAIN" ;;
  esac
fi

if $unchanged; then
  [ "$problems" -eq 0 ] || die "dry run found $problems problem(s); nothing was pushed"
  echo "publish: nothing to publish; $PUBLIC_REMOTE/$BRANCH already matches $BRANCH"
  exit 0
fi

echo "Source:   $BRANCH $(git log -1 --format='%h %s' "$source_commit")"
echo "Target:   $PUBLIC_REMOTE/$BRANCH ($public_url)"
echo "Author:   $publish_name <$publish_email>"
if [ ${#excluded[@]} -gt 0 ]; then
  echo "Excluded: ${#excluded[@]} path(s) from $EXCLUDE_LIST"
  printf '  %s\n' "${excluded[@]}"
else
  echo "Excluded: nothing"
fi
if $first; then
  echo "Changes:  first publication, $(git ls-tree -r --name-only "$tree" | wc -l | tr -d ' ') files"
else
  echo "Changes:"
  git --no-pager diff --stat "$public_head" "$tree"
  last_source=""
  [ -z "$last_published" ] \
    || last_source=$(git log -1 --format=%B "$last_published" | sed -n "s/^$TRAILER: //p" | tail -n 1)
  if [ -n "$last_source" ] && git cat-file -e "$last_source^{commit}" 2>/dev/null; then
    echo "Source commits since the last publication:"
    git --no-pager log --format='  %h %s' "$last_source..$source_commit"
  fi
fi

if $dry_run; then
  [ "$problems" -eq 0 ] || die "dry run found $problems problem(s); nothing was pushed"
  echo "publish: dry run passed; nothing was pushed"
  exit 0
fi

full_message=$(printf '%s\n\n%s: %s' "$message" "$TRAILER" "$source_commit")
parent=()
$first || parent=(-p "$public_head")
snapshot=$(printf '%s\n' "$full_message" \
  | GIT_AUTHOR_NAME=$publish_name GIT_AUTHOR_EMAIL=$publish_email \
    GIT_COMMITTER_NAME=$publish_name GIT_COMMITTER_EMAIL=$publish_email \
    git commit-tree "$tree" ${parent[@]+"${parent[@]}"} -F -)
receipt_command="git update-ref $PUBLISHED_REF $snapshot"
# No force: the push fails instead of overwriting commits in the public repository.
if ! git push "$PUBLIC_REMOTE" "$snapshot:refs/heads/$BRANCH"; then
  # A push can arrive even when the client reports a failure, for example on a dropped connection.
  git fetch --quiet --no-tags "$PUBLIC_REMOTE" 2>/dev/null \
    || die "push failed, and '$PUBLIC_REMOTE' could not be read again; if $PUBLIC_REMOTE/$BRANCH is $snapshot, run: $receipt_command"
  [ "$(git rev-parse --verify -q "refs/remotes/$PUBLIC_REMOTE/$BRANCH" || true)" = "$snapshot" ] \
    || die "push failed; nothing was published"
  warn "the push reported a failure, but $PUBLIC_REMOTE/$BRANCH is the new commit; treating it as published"
fi
git update-ref "$PUBLISHED_REF" "$snapshot" \
  || die "published $snapshot, but the local receipt was not written; run: $receipt_command"
echo "publish: published $(git rev-parse --short "$snapshot") to $PUBLIC_REMOTE/$BRANCH"
echo "publish: to build an application release from it, see docs/releases.md"
