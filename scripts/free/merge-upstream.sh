#!/usr/bin/env bash
# Merge an upstream VoiceInk tag into the current branch (main of VoiceInk-Free).
#
#   scripts/free/merge-upstream.sh vX.Y
#
# The tag must already be fetched. The script only commits locally, it never pushes.
#
# Conflicts are resolved only in files owned by this fork (.github, README.ru.md,
# appcast-free.xml, scripts/free): our version wins, files we deleted stay deleted.
# Any other conflict, a change to .github/workflows coming from upstream, or app code
# that differs from the tag after the merge undoes the merge and exits with an error:
# merge by hand then.
#
# Exit codes: 0 merged or already up to date, 1 needs a manual merge, 2 usage error.

set -euo pipefail

TAG="${1:-}"
[[ "$TAG" =~ ^v[0-9]+\.[0-9]+$ ]] || { echo "usage: $0 vX.Y" >&2; exit 2; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

# Paths this fork owns. Everything else must stay identical to upstream.
FORK_PATHS=(.github README.md README.ru.md appcast-free.xml scripts/free)
# Fork-owned paths where a conflict is resolved in our favour (README.md is merged by hand).
OURS_PATHS=(.github README.ru.md appcast-free.xml scripts/free)

log() { printf '[merge-upstream] %s\n' "$*"; }
fail() { printf '[merge-upstream] error: %s\n' "$*" >&2; exit 1; }

git rev-parse -q --verify "refs/tags/$TAG^{commit}" >/dev/null || fail "tag $TAG not found, fetch it first"
[[ -z "$(git status --porcelain)" ]] || fail "working tree is not clean"

if git merge-base --is-ancestor "$TAG" HEAD; then
    log "$TAG is already merged"
    exit 0
fi

BEFORE="$(git rev-parse HEAD)"
undo() {
    git merge --abort 2>/dev/null || true
    git reset -q --hard "$BEFORE"
    fail "$*"
}

is_ours() {
    local path="$1" owned
    for owned in "${OURS_PATHS[@]}"; do
        [[ "$path" == "$owned" || "$path" == "$owned"/* ]] && return 0
    done
    return 1
}

log "merging $TAG into $(git rev-parse --abbrev-ref HEAD) at ${BEFORE:0:8}"
if ! git merge --no-ff --no-edit -m "Merge upstream VoiceInk $TAG" "$TAG" >/dev/null; then
    conflicts="$(git diff --name-only --diff-filter=U)"
    [[ -n "$conflicts" ]] || undo "merge of $TAG failed without conflicts"
    while IFS= read -r path; do
        is_ours "$path" || undo "conflict in $path, merge $TAG by hand"
        if git cat-file -e "$BEFORE:$path" 2>/dev/null; then
            git checkout -q --ours -- "$path"
            git add -- "$path"
            log "conflict in $path: kept our version"
        else
            git rm -q -- "$path"
            log "conflict in $path: kept it deleted"
        fi
    done <<<"$conflicts"
    git -c core.editor=true commit -q --no-edit || undo "could not commit the merge of $TAG"
fi

# Workflows from upstream would run in this repository: never take them automatically.
if [[ -n "$(git diff --name-only "$BEFORE" HEAD -- .github/workflows)" ]]; then
    undo "$TAG changes .github/workflows, merge it by hand"
fi

# The app code must be exactly upstream's: this fork only changes its own files.
exclude=()
for path in "${FORK_PATHS[@]}"; do exclude+=(":(exclude)$path"); done
if ! git diff --quiet "$TAG" HEAD -- . "${exclude[@]}"; then
    git diff --stat "$TAG" HEAD -- . "${exclude[@]}" >&2
    undo "after the merge the app code differs from $TAG, merge it by hand"
fi

log "merged $TAG: $(git rev-parse --short HEAD)"
