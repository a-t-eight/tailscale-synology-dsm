#!/usr/bin/env bash
set -euo pipefail

work_branch="$1"
upstream_commit="$2"

if [ "$(git branch --show-current)" != "$work_branch" ]; then
  echo "FAIL: worktree branch differs from the configured candidate branch." >&2
  exit 1
fi

if ! git merge-base --is-ancestor "$upstream_commit" HEAD; then
  echo "FAIL: worktree HEAD does not descend from the pinned candidate upstream." >&2
  exit 1
fi

git diff --cached --check
staged_scripts="$(mktemp)"
trap 'rm -f -- "$staged_scripts"' EXIT
git diff --cached --name-only --diff-filter=ACMRT -z -- '*.sh' '*.bash' > "$staged_scripts"

while IFS= read -r -d '' script; do
  if ! git show ":$script" | bash -n; then
    printf 'FAIL: invalid staged shell script: %s\n' "$script" >&2
    exit 1
  fi
done < "$staged_scripts"
