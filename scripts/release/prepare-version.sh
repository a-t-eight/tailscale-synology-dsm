#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
CONTROL_WORKTREE="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
ACCEPTED_MANIFEST="$CONTROL_WORKTREE/release/manifest.yaml"

# shellcheck source=common.sh
. "$SCRIPT_DIR/common.sh"

usage() {
  cat << 'USAGE'
Usage:
  bash scripts/release/prepare-version.sh \
    --source-repo PATH \
    --candidate-manifest PATH \
    --target-worktree ABSOLUTE_PATH \
    [--plan-only | --confirm-create]

Without --confirm-create, validate inputs and report the plan only. Install
the exact upstream tag in the local source repository before running this
command. Adapt the downstream commits in the resulting worktree and regenerate
patches from the reviewed, signed stack.
USAGE
}

SOURCE_REPO=""
CANDIDATE_MANIFEST=""
TARGET_WORKTREE=""
CONFIRM_CREATE=0
PLAN_ONLY=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --source-repo | --candidate-manifest | --target-worktree)
      if [ "$#" -lt 2 ]; then
        release_fail "$1 requires a path"
        exit 2
      fi
      case "$1" in
        --source-repo) SOURCE_REPO="$2" ;;
        --candidate-manifest) CANDIDATE_MANIFEST="$2" ;;
        --target-worktree) TARGET_WORKTREE="$2" ;;
      esac
      shift
      ;;
    --plan-only)
      PLAN_ONLY=1
      ;;
    --confirm-create)
      CONFIRM_CREATE=1
      ;;
    --help | -h)
      usage
      exit 0
      ;;
    *)
      release_fail "unsupported option: $1"
      exit 2
      ;;
  esac
  shift
done

if [ "$CONFIRM_CREATE" -eq 1 ] && [ "$PLAN_ONLY" -eq 1 ]; then
  release_fail "--plan-only and --confirm-create are mutually exclusive"
  exit 2
fi

if [ -z "$SOURCE_REPO" ] || [ -z "$CANDIDATE_MANIFEST" ] || [[ "$TARGET_WORKTREE" != /* ]]; then
  usage >&2
  exit 2
fi

release_require_worktree "$SOURCE_REPO"
release_require_clean_worktree "$SOURCE_REPO"
release_validate_candidate_input "$CANDIDATE_MANIFEST" "$ACCEPTED_MANIFEST"
CANDIDATE_MANIFEST="$(realpath -e -- "$CANDIDATE_MANIFEST")"

TRUST_MANIFEST="$CANDIDATE_MANIFEST"
if release_legacy_candidate_input "$CANDIDATE_MANIFEST"; then
  TRUST_MANIFEST="$CONTROL_WORKTREE/tests/releases/v1.106.7-r1/release-identity.yaml"
  release_validate_candidate_result "$TRUST_MANIFEST" "$CONTROL_WORKTREE"
fi
bash "$CONTROL_WORKTREE/scripts/release/verify-upstream-tag.sh" \
  --source-repo "$SOURCE_REPO" --manifest "$TRUST_MANIFEST"

UPSTREAM_TAG="$(release_manifest_get "$CANDIDATE_MANIFEST" upstream.tag)"
UPSTREAM_COMMIT="$(release_manifest_get "$CANDIDATE_MANIFEST" upstream.commit)"
BASELINE_UPSTREAM="$(release_manifest_get "$CANDIDATE_MANIFEST" baseline.upstream_commit)"
BASELINE_RELEASE="$(release_manifest_get "$CANDIDATE_MANIFEST" baseline.release_commit)"
BASELINE_TREE="$(release_manifest_get "$CANDIDATE_MANIFEST" baseline.release_tree)"
WORK_BRANCH="$(release_manifest_get "$CANDIDATE_MANIFEST" branches.work)"
RELEASE_BRANCH="$(release_manifest_get "$CANDIDATE_MANIFEST" branches.release)"

if [ "$(release_clean_git -C "$SOURCE_REPO" rev-parse --verify "refs/tags/$UPSTREAM_TAG^{commit}")" != "$UPSTREAM_COMMIT" ]; then
  release_fail "local upstream tag does not match the candidate pin"
  exit 1
fi
if [ "$(release_clean_git -C "$SOURCE_REPO" rev-parse --verify "$BASELINE_RELEASE^{tree}")" != "$BASELINE_TREE" ] ||
  ! release_clean_git -C "$SOURCE_REPO" merge-base --is-ancestor "$BASELINE_UPSTREAM" "$BASELINE_RELEASE" ||
  ! release_clean_git -C "$SOURCE_REPO" merge-base "$BASELINE_UPSTREAM" "$UPSTREAM_COMMIT" > /dev/null; then
  release_fail "source repository does not contain the expected accepted baseline and ancestry"
  exit 1
fi

START_COMMIT="$UPSTREAM_COMMIT"
PREDECESSOR_MANIFEST="$(release_candidate_predecessor_manifest "$CONTROL_WORKTREE" "$CANDIDATE_MANIFEST")"
if [ -n "$PREDECESSOR_MANIFEST" ]; then
  START_COMMIT="$(release_manifest_get "$CANDIDATE_MANIFEST" source_base.commit)"
  if [ "$(release_clean_git -C "$SOURCE_REPO" rev-parse HEAD)" != "$START_COMMIT" ]; then
    release_fail "source repository must be the clean preceding candidate worktree"
    exit 1
  fi
  bash "$CONTROL_WORKTREE/scripts/release/validate-release.sh" \
    --source-worktree "$SOURCE_REPO" --manifest "$PREDECESSOR_MANIFEST" --role candidate --fast
fi

if [ -e "$TARGET_WORKTREE" ] || [ -L "$TARGET_WORKTREE" ]; then
  release_fail "target worktree path already exists"
  exit 1
fi
TARGET_WORKTREE="$(realpath -m -- "$TARGET_WORKTREE")"
if [ ! -d "$(dirname "$TARGET_WORKTREE")" ]; then
  release_fail "target worktree parent directory must exist"
  exit 1
fi

REGISTERED_WORKTREES="$(release_clean_git -C "$SOURCE_REPO" worktree list --porcelain)"
while IFS= read -r line; do
  [[ "$line" == 'worktree '* ]] || continue
  registered="${line#worktree }"
  if [[ "$TARGET_WORKTREE" == "$registered" || "$TARGET_WORKTREE" == "$registered"/* ]]; then
    release_fail "target must be outside registered worktrees"
    exit 1
  fi
done <<< "$REGISTERED_WORKTREES"

for branch in "$WORK_BRANCH" "$RELEASE_BRANCH"; do
  if release_clean_git -C "$SOURCE_REPO" show-ref --verify --quiet "refs/heads/$branch"; then
    release_fail "target local branch already exists: $branch"
    exit 1
  fi

  remote_rc=0
  release_clean_git -C "$SOURCE_REPO" ls-remote --exit-code --heads origin "refs/heads/$branch" > /dev/null ||
    remote_rc=$?
  case "$remote_rc" in
    2) ;;
    0)
      release_fail "target remote branch already exists: $branch"
      exit 1
      ;;
    *)
      release_fail "could not verify the target branch on origin: $branch"
      exit 1
      ;;
  esac
done

printf 'Candidate input:       %s\n' "$CANDIDATE_MANIFEST"
printf 'Upstream tag / commit: %s / %s\n' "$UPSTREAM_TAG" "$UPSTREAM_COMMIT"
printf 'Accepted source base:  %s / %s\n' "$BASELINE_RELEASE" "$BASELINE_TREE"
printf 'Worktree start commit: %s\n' "$START_COMMIT"
printf 'Target work branch:    %s\n' "$WORK_BRANCH"
printf 'Target worktree:       %s\n' "$TARGET_WORKTREE"

if [ "$CONFIRM_CREATE" -eq 0 ]; then
  release_pass "version preparation plan is valid."
  exit 0
fi

release_clean_git -c core.hooksPath=/dev/null -C "$SOURCE_REPO" worktree add -b "$WORK_BRANCH" "$TARGET_WORKTREE" "$START_COMMIT"

bash "$CONTROL_WORKTREE/scripts/setup-worktree.sh" \
  --worktree "$TARGET_WORKTREE" \
  --control-worktree "$CONTROL_WORKTREE" \
  --role work \
  --candidate-manifest "$CANDIDATE_MANIFEST"

release_pass "candidate worktree created and configured at the pinned start commit."
