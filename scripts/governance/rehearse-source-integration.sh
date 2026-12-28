#!/usr/bin/env bash
set -euo pipefail

CONTROL_WORKTREE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=scripts/release/common.sh
. "$CONTROL_WORKTREE/scripts/release/common.sh"

usage() {
  cat << 'USAGE'
Usage:
  bash scripts/governance/rehearse-source-integration.sh \
    --source-worktree PATH \
    --manifest PATH \
    --expected-base FULL_SHA \
    --expected-head FULL_SHA \
    --expected-evidence-sha256 SHA256

Rehearse a sealed candidate's exact source fast-forward in a new local bare
repository. The evidence pin is the SHA-256 of the candidate's SHA256SUMS file.
This command has no live integration mode and grants no approval.
USAGE
}

stop() {
  release_fail "$1"
  exit 1
}

source_worktree=""
manifest=""
expected_base=""
expected_head=""
expected_evidence_sha256=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --help | -h)
      usage
      exit 0
      ;;
    --source-worktree | --manifest | --expected-base | --expected-head | --expected-evidence-sha256)
      [ "$#" -ge 2 ] || stop "missing value for $1"
      case "$1" in
        --source-worktree) source_worktree="$2" ;;
        --manifest) manifest="$2" ;;
        --expected-base) expected_base="$2" ;;
        --expected-head) expected_head="$2" ;;
        --expected-evidence-sha256) expected_evidence_sha256="$2" ;;
      esac
      shift 2
      ;;
    *) stop "unsupported option: $1" ;;
  esac
done

[[ "$expected_base" =~ ^[0-9a-f]{40}$ && "$expected_head" =~ ^[0-9a-f]{40}$ ]] ||
  stop "expected base and head must be full lowercase Git SHAs"
[[ "$expected_evidence_sha256" =~ ^[0-9a-f]{64}$ ]] ||
  stop "expected evidence pin must be a lowercase SHA-256"

# Clear caller overrides for the index, objects, refs and Git configuration.
git_local_env="$(git rev-parse --local-env-vars)"
while IFS= read -r variable; do
  unset "$variable"
done <<< "$git_local_env"
unset BASH_ENV ENV
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0
export GIT_ALLOW_PROTOCOL=file GIT_NO_LAZY_FETCH=1 GIT_TERMINAL_PROMPT=0

rehearsal_git() {
  git --no-replace-objects -c core.hooksPath=/dev/null -c core.fsmonitor=false "$@"
}

require_clean() {
  local status
  status="$(rehearsal_git -C "$1" status --porcelain=v1 --untracked-files=all --ignore-submodules=none)"
  [ -z "$status" ] || stop "worktree is not clean: $1"
}

[ -n "$source_worktree" ] || stop "--source-worktree is required"
source_worktree="$(cd "$source_worktree" && pwd -P)"
release_require_worktree "$source_worktree" || exit 1
require_clean "$CONTROL_WORKTREE"
require_clean "$source_worktree"
control_head="$(rehearsal_git -C "$CONTROL_WORKTREE" rev-parse --verify HEAD)"

[ -f "$manifest" ] || stop "candidate result manifest is unavailable"
manifest="$(realpath -e -- "$manifest")"
release_validate_manifest "$manifest" || exit 1
[ "$(release_manifest_get "$manifest" status)" = unaccepted ] ||
  stop "source rehearsal requires an unaccepted candidate result"
[ "$(release_manifest_get "$manifest" upstream.commit)" = "$expected_base" ] ||
  stop "expected base differs from the candidate upstream commit"
[ "$(release_manifest_get "$manifest" downstream.release_commit)" = "$expected_head" ] ||
  stop "expected head differs from the candidate source commit"
tag_object="$(release_manifest_get "$manifest" upstream.tag_object)"
[[ "$tag_object" =~ ^[0-9a-f]{40}$ ]] ||
  stop "candidate must pin the annotated upstream tag object"
work_branch="$(release_manifest_get "$manifest" branches.work)"
target="refs/heads/$(release_manifest_get "$manifest" branches.release)"
rehearsal_git check-ref-format "$target" || stop "invalid candidate release branch"
evidence_root="$CONTROL_WORKTREE/$(release_manifest_get "$manifest" paths.evidence)"
[ "$manifest" = "$evidence_root/release-identity.yaml" ] ||
  stop "candidate manifest is not inside its declared evidence tree"

require_source_identity() {
  [ "$(rehearsal_git -C "$source_worktree" symbolic-ref -q HEAD)" = "refs/heads/$work_branch" ] ||
    stop "source worktree must be on the candidate work branch"
  [ "$(rehearsal_git -C "$source_worktree" rev-parse --verify HEAD)" = "$expected_head" ] ||
    stop "source worktree HEAD differs from the expected head"
}

require_sealed_evidence() {
  local observed
  observed="$(sha256sum < "$evidence_root/SHA256SUMS")" || stop "candidate evidence seal is unavailable"
  [ "${observed%% *}" = "$expected_evidence_sha256" ] ||
    stop "candidate evidence seal differs from the expected SHA-256"
  release_validate_candidate_evidence "$evidence_root"
}

require_source_identity
require_sealed_evidence || exit 1
replacement_refs="$(rehearsal_git -C "$source_worktree" for-each-ref refs/replace)"
[ -z "$replacement_refs" ] ||
  stop "source worktree has Git replacement refs"
grafts="$(rehearsal_git -C "$source_worktree" rev-parse --path-format=absolute --git-path info/grafts)"
[ ! -s "$grafts" ] || stop "source worktree has a Git graft file"

scratch="$(mktemp -d "${TMPDIR:-/tmp}/rehearse-source-integration.XXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
export TMPDIR="$scratch"

bash "$CONTROL_WORKTREE/scripts/release/validate-release.sh" \
  --control-worktree "$CONTROL_WORKTREE" --source-worktree "$source_worktree" \
  --manifest "$manifest" --role candidate --fast --round-trip

bare="$scratch/source.git"
rehearsal_git init --bare --quiet --template= --object-format=sha1 "$bare"
scratch_git() {
  rehearsal_git --git-dir="$bare" "$@"
}

# Import the exact objects without creating a remote or consulting real refs.
printf '%s\n' "$expected_head" |
  rehearsal_git -C "$source_worktree" pack-objects --revs --stdout --quiet |
  scratch_git index-pack --stdin > /dev/null

chain="$(scratch_git rev-list --reverse --parents "$expected_base..$expected_head")"
[ -n "$chain" ] || stop "candidate source stack is empty"
parent="$expected_base"
commit_count=0
while IFS=' ' read -r commit observed_parent extra; do
  [ "$observed_parent" = "$parent" ] && [ -z "$extra" ] ||
    stop "candidate source is not a direct linear chain at $commit"
  parent="$commit"
  commit_count=$((commit_count + 1))
done <<< "$chain"
[ "$parent" = "$expected_head" ] || stop "candidate chain does not end at the expected head"

[ -z "$(scratch_git remote)" ] || stop "rehearsal repository has a remote"
zero_oid="0000000000000000000000000000000000000000"
scratch_git update-ref --no-deref "$target" "$expected_base" "$zero_oid"
scratch_git update-ref --no-deref "$target" "$expected_head" "$expected_base"
[ "$(scratch_git rev-parse --verify "$target")" = "$expected_head" ] ||
  stop "rehearsed release ref differs from the expected head"

# Retrying with the old base must fail and leave the target at the reviewed tip.
if scratch_git update-ref --no-deref "$target" "$expected_head" "$expected_base" 2> "$scratch/stale-error"; then
  stop "scratch target accepted a stale expected base"
fi
[ "$(scratch_git rev-parse --verify "$target")" = "$expected_head" ] ||
  stop "stale attempt changed the rehearsed release ref"

signers="$(release_manifest_get "$manifest" validation.ssh_allowed_signers_path)"
expected_signers_sha="$(release_manifest_get "$manifest" validation.ssh_allowed_signers_sha256)"
signers_sha="$(sha256sum < "$CONTROL_WORKTREE/$signers")"
[ "${signers_sha%% *}" = "$expected_signers_sha" ] ||
  stop "local rehearsal signers differ from the pinned trust file"
while IFS=' ' read -r commit _; do
  scratch_git -c "gpg.ssh.allowedSignersFile=$CONTROL_WORKTREE/$signers" \
    verify-commit "$commit" 2> "$scratch/verify-error" || {
    cat "$scratch/verify-error" >&2
    stop "signed commit failed verification in the rehearsal repository: $commit"
  }
done <<< "$chain"

require_clean "$CONTROL_WORKTREE"
[ "$(rehearsal_git -C "$CONTROL_WORKTREE" rev-parse --verify HEAD)" = "$control_head" ] ||
  stop "control worktree HEAD changed during the rehearsal"
require_clean "$source_worktree"
require_source_identity
require_sealed_evidence || exit 1

printf 'PASS: local fast-forward %s from %s to %s preserved %s signed commits.\n' \
  "$target" "$expected_base" "$expected_head" "$commit_count"
printf 'PASS: stale expected base was refused and the scratch target retained the exact head.\n'
printf 'NOTICE: local rehearsal only. A separate owner decision and GitHub protection checks are required.\n'
