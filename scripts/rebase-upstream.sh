#!/usr/bin/env bash
# Rebases the current branch on KOReader's newest stable release, then runs the tests.
#   scripts/rebase-upstream.sh [tag]
# Nothing is pushed. On a conflict: fix it, `git rebase --continue`, run this again.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

[[ -z "$(git status --porcelain --untracked-files=no)" ]] || { echo 'Commit or stash your changes first.' >&2; exit 1; }
[[ "$(git branch --show-current)" != "" ]] || { echo 'Check out a branch first.' >&2; exit 1; }

git fetch --no-tags https://github.com/koreader/koreader.git '+refs/tags/v2*:refs/tags/v2*'
tag="${1:-$(git tag --list 'v2*' --sort=-version:refname | head -1)}"

if git merge-base --is-ancestor "${tag}" HEAD; then
    echo "Already on ${tag} or newer."
else
    git branch --force "before-${tag}" # the way back
    git rebase "${tag}"
fi
git submodule update --init --recursive --depth 1
tools/margin/run-tests.sh all
echo "Done: on ${tag}. Read docs/core-patches.md and check each hook still fits."
