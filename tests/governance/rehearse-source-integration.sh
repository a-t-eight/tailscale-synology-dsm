#!/usr/bin/env bash
set -euo pipefail

CONTROL="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=scripts/release/common.sh
. "$CONTROL/scripts/release/common.sh"

[ "$#" -eq 2 ] || {
  echo "Usage: bash tests/governance/rehearse-source-integration.sh SOURCE_WORKTREE CANDIDATE_MANIFEST" >&2
  exit 2
}

source_original="$(cd "$1" && pwd -P)"
manifest_original="$(realpath -e -- "$2")"
base="$(release_manifest_get "$manifest_original" upstream.commit)"
head="$(release_manifest_get "$manifest_original" downstream.release_commit)"
tag="$(release_manifest_get "$manifest_original" upstream.tag)"
revision="$(release_manifest_get "$manifest_original" downstream.revision)"
work_branch="$(release_manifest_get "$manifest_original" branches.work)"
evidence="$(release_manifest_get "$manifest_original" paths.evidence)"
patches="$(release_manifest_get "$manifest_original" paths.patch_series)"
signers="$(release_manifest_get "$manifest_original" validation.ssh_allowed_signers_path)"
candidate_input="release/candidates/$tag-$revision.yaml"
predecessor="$(release_manifest_get "$manifest_original" source_base.candidate 2> /dev/null || true)"
fixture_paths=("$signers" release/manifest.yaml "$candidate_input" "$evidence" "$patches" "release/upstream/$tag")
if [ -n "$predecessor" ]; then
  fixture_paths+=("release/candidates/$predecessor.yaml" "tests/releases/$predecessor/release-identity.yaml")
fi

scratch="$(mktemp -d "${TMPDIR:-/tmp}/test-source-integration.XXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
export TMPDIR="$scratch"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0
export GIT_ALLOW_PROTOCOL=file GIT_NO_LAZY_FETCH=1 GIT_TERMINAL_PROMPT=0

fixture_git() {
  release_clean_git -c core.hooksPath=/dev/null -c core.fsmonitor=false \
    -c user.name='Rehearsal Fixture' -c user.email=rehearsal@example.invalid "$@"
}

control="$scratch/control"
source="$scratch/source"
manifest="$control/$evidence/release-identity.yaml"
mkdir -p "$control/scripts/governance" "$control/scripts/release"
fixture_git -C "$CONTROL" archive HEAD -- "${fixture_paths[@]}" | tar -x -C "$control"
cp "$CONTROL/scripts/governance/rehearse-source-integration.sh" "$control/scripts/governance/"
cp "$CONTROL/scripts/release/"{common,validate-release,verify-upstream-tag}.sh "$control/scripts/release/"
fixture_git -C "$control" init --quiet --template=
fixture_git -C "$control" add -- "${fixture_paths[@]}" scripts/governance/rehearse-source-integration.sh \
  scripts/release/common.sh scripts/release/validate-release.sh scripts/release/verify-upstream-tag.sh
fixture_git -C "$control" commit --quiet --no-gpg-sign --signoff -m 'Seed local fixture'
fixture_git clone --quiet --shared --template= --single-branch --branch "$work_branch" \
  -- "$source_original" "$source"
fixture_git -C "$source" config --local --remove-section remote.origin

seal_sha="$(sha256sum < "$control/$evidence/SHA256SUMS")"
seal_sha="${seal_sha%% *}"
run_rehearsal() {
  bash "$control/scripts/governance/rehearse-source-integration.sh" \
    --source-worktree "$source" --manifest "$manifest" \
    --expected-base "$1" --expected-head "$2" --expected-evidence-sha256 "$3"
}

expect_rejection() {
  local name="$1" message="$2"
  shift 2
  if run_rehearsal "$@" > "$scratch/rehearsal.log" 2>&1 ||
    ! grep -Fq -- "$message" "$scratch/rehearsal.log"; then
    cat "$scratch/rehearsal.log" >&2
    printf 'FAIL: %s\n' "$name" >&2
    return 1
  fi
  printf 'PASS: %s was rejected.\n' "$name"
}

mkdir "$scratch/hooks"
cat > "$scratch/hooks/reference-transaction" << 'HOOK'
#!/usr/bin/env bash
touch "$REHEARSAL_UNEXPECTED_HOOK"
exit 1
HOOK
chmod +x "$scratch/hooks/reference-transaction"
GIT_DIR="$control/.git" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath \
  GIT_CONFIG_VALUE_0="$scratch/hooks" REHEARSAL_UNEXPECTED_HOOK="$scratch/unexpected-hook" \
  run_rehearsal "$base" "$head" "$seal_sha" > "$scratch/rehearsal.log" 2>&1 || {
  cat "$scratch/rehearsal.log" >&2
  exit 1
}
grep -F 'PASS: local fast-forward' "$scratch/rehearsal.log"
grep -F 'PASS: stale expected base was refused' "$scratch/rehearsal.log"
[ ! -e "$scratch/unexpected-hook" ]
printf 'PASS: inherited Git directory and reference hook overrides were ignored.\n'

expect_rejection 'mismatched upstream base pin' 'expected base differs' "$head" "$head" "$seal_sha"
expect_rejection 'mismatched reviewed head pin' 'expected head differs' "$base" "$base" "$seal_sha"
zero_sha256="$(printf '%064d' 0)"
expect_rejection 'incorrect evidence seal pin' 'evidence seal differs' "$base" "$head" "$zero_sha256"
RELEASE_PROTECTED_BASE_WORKTREE="$control" \
  expect_rejection 'mismatched protected trust base' 'protected base does not descend' "$base" "$head" "$seal_sha"

touch "$source/untracked-rehearsal-fixture"
expect_rejection 'dirty source worktree' "worktree is not clean: $source" "$base" "$head" "$seal_sha"
rm -- "$source/untracked-rehearsal-fixture"
touch "$control/untracked-rehearsal-fixture"
expect_rejection 'dirty control worktree' "worktree is not clean: $control" "$base" "$head" "$seal_sha"
rm -- "$control/untracked-rehearsal-fixture"

fixture_git -C "$source" switch --quiet --detach "$head"
expect_rejection 'detached candidate role' 'must be on the candidate work branch' "$base" "$head" "$seal_sha"
fixture_git -C "$source" switch --quiet "$work_branch"
fixture_git -C "$source" branch -m rehearsal-original
fixture_git -C "$source" switch --quiet -c "$work_branch" "$head^"
expect_rejection 'changed work branch head' 'HEAD differs from the expected head' "$base" "$head" "$seal_sha"
fixture_git -C "$source" switch --quiet --detach "$head"
fixture_git -C "$source" branch -m "$work_branch" rehearsal-moved
fixture_git -C "$source" switch --quiet rehearsal-original
fixture_git -C "$source" branch -m "$work_branch"

cp "$control/$patches/series" "$scratch/series.original"
tac "$scratch/series.original" > "$control/$patches/series"
fixture_git -C "$control" add -- "$patches/series"
fixture_git -C "$control" commit --quiet --no-gpg-sign --signoff -m 'Reverse the patch order'
expect_rejection 'reordered patch series' 'candidate series and source commit counts or order differ' "$base" "$head" "$seal_sha"
cp "$scratch/series.original" "$control/$patches/series"
fixture_git -C "$control" add -- "$patches/series"
fixture_git -C "$control" commit --quiet --no-gpg-sign --signoff -m 'Restore the patch order'

fixture_git -C "$source" commit --allow-empty --quiet --no-gpg-sign --signoff -m 'Unsigned fixture'
unsigned_head="$(fixture_git -C "$source" rev-parse --verify HEAD)"
python3 - "$manifest" "$unsigned_head" << 'PY'
from hashlib import sha256
import json
from pathlib import Path
import sys

manifest = Path(sys.argv[1])
data = json.loads(manifest.read_text())
data["downstream"]["release_commit"] = sys.argv[2]
manifest.write_text(json.dumps(data) + "\n")
seal = manifest.parent / "SHA256SUMS"
entries = seal.read_text().splitlines()
for index, entry in enumerate(entries):
    relative = entry.split("  ", 1)[1].removeprefix("./")
    if relative == manifest.name:
        entries[index] = f"{sha256(manifest.read_bytes()).hexdigest()}  {manifest.name}"
        break
else:
    raise SystemExit("candidate manifest is missing from the fixture seal")
seal.write_text("\n".join(entries) + "\n")
PY
fixture_git -C "$control" add -- "$evidence/release-identity.yaml" "$evidence/SHA256SUMS"
fixture_git -C "$control" commit --quiet --no-gpg-sign --signoff -m 'Pin unsigned source fixture'
seal_sha="$(sha256sum < "$control/$evidence/SHA256SUMS")"
if release_legacy_candidate_input "$CONTROL/$candidate_input"; then
  expect_rejection 'altered frozen candidate result' 'historical v1.106.7-r1 result differs' "$base" "$unsigned_head" "${seal_sha%% *}"
else
  expect_rejection 'unsigned source commit' 'has signature status N' "$base" "$unsigned_head" "${seal_sha%% *}"
fi
