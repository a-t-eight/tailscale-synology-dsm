#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(
  cd \
    "$(dirname "${BASH_SOURCE[0]}")" &&
    pwd
)"

# shellcheck source=common.sh
. "${SCRIPT_DIR}/common.sh"

CONTROL_WORKTREE="$(
  cd \
    "${SCRIPT_DIR}/../.." &&
    pwd
)"
SOURCE_WORKTREE=""
MANIFEST=""
OUTPUT_ROOT=""
ROLE="release"
CONFIRM_BUILD=0
DRY_RUN=0

usage() {
  cat << 'USAGE'
Usage:
  bash scripts/release/build-candidate.sh \
    --source-worktree PATH \
    [--control-worktree PATH] \
    [--manifest PATH] \
    --output-root ABSOLUTE_PATH \
    [--role release|candidate|accepted] \
    [--confirm-build]

Use --dry-run to validate the build plan. The output root must be a new
directory outside the registered worktrees. For a new version, use an explicit
result manifest from the first build and --role candidate to reproduce it.
USAGE
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --control-worktree)
      CONTROL_WORKTREE="$2"
      shift
      ;;
    --source-worktree)
      SOURCE_WORKTREE="$2"
      shift
      ;;
    --manifest)
      MANIFEST="$2"
      shift
      ;;
    --output-root)
      OUTPUT_ROOT="$2"
      shift
      ;;
    --role)
      ROLE="$2"
      shift
      ;;
    --confirm-build)
      CONFIRM_BUILD=1
      ;;
    --dry-run)
      DRY_RUN=1
      ;;
    --help | -h)
      usage
      exit 0
      ;;
    *)
      release_fail "unsupported option: $1"
      usage >&2
      exit 2
      ;;
  esac
  shift
done

case "$ROLE" in
  release | candidate | accepted) ;;
  *)
    release_fail "--role must be release, candidate or accepted"
    exit 2
    ;;
esac

if [ -z "$SOURCE_WORKTREE" ] || [[ "$OUTPUT_ROOT" != /* ]]; then
  release_fail "--source-worktree and an absolute --output-root are required"
  exit 2
fi

if [ "$ROLE" = candidate ] && [ -z "$MANIFEST" ]; then
  release_fail "candidate reproduction requires an explicit --manifest"
  exit 2
fi

if [ -z "$MANIFEST" ]; then
  MANIFEST="${CONTROL_WORKTREE}/release/manifest.yaml"
fi

release_require_worktree "$CONTROL_WORKTREE" || exit 1
release_require_worktree "$SOURCE_WORKTREE" || exit 1
release_validate_manifest "$MANIFEST" || exit 1
release_require_clean_worktree "$SOURCE_WORKTREE" || exit 1

if [ -d /usr/syno ] ||
  [ -f /etc.defaults/VERSION ]; then
  release_fail "candidate builds must not run on a Synology DSM host"
  exit 1
fi

PACKAGE_VERSION="$(release_manifest_get "$MANIFEST" package.version)"
BUILD_RELATIVE="$(release_manifest_get "$MANIFEST" paths.build_entrypoint)"
INSPECTOR_RELATIVE="$(release_manifest_get "$MANIFEST" paths.spk_inspector)"
BUILD_ENTRYPOINT="$(release_resolve_path "$SOURCE_WORKTREE" "$BUILD_RELATIVE")"
SPK_INSPECTOR="$(release_resolve_path "$CONTROL_WORKTREE" "$INSPECTOR_RELATIVE")"

if [ -e "$OUTPUT_ROOT" ] || [ -L "$OUTPUT_ROOT" ]; then
  release_fail "output root already exists: $OUTPUT_ROOT"
  exit 1
fi
OUTPUT_ROOT="$(realpath -m -- "$OUTPUT_ROOT")"
if [ ! -d "$(dirname "$OUTPUT_ROOT")" ]; then
  release_fail "output root parent directory must exist"
  exit 1
fi
for repo in "$SOURCE_WORKTREE" "$CONTROL_WORKTREE"; do
  registered_worktrees="$(release_clean_git -C "$repo" worktree list --porcelain)"
  while IFS= read -r line; do
    [[ "$line" == 'worktree '* ]] || continue
    registered="${line#worktree }"
    if [[ "$OUTPUT_ROOT" == "$registered" || "$OUTPUT_ROOT" == "$registered"/* ]]; then
      release_fail "candidate output must be outside registered worktrees"
      exit 1
    fi
  done <<< "$registered_worktrees"
done

if [ ! -x "$BUILD_ENTRYPOINT" ]; then
  release_fail "build entrypoint is missing or not executable: ${BUILD_ENTRYPOINT}"
  exit 1
fi

if [ ! -x "$SPK_INSPECTOR" ]; then
  release_fail "SPK inspector is missing or not executable: ${SPK_INSPECTOR}"
  exit 1
fi

printf '=== Candidate build plan ===\n'
printf 'Source worktree: %s\n' "$SOURCE_WORKTREE"
printf 'Control worktree: %s\n' "$CONTROL_WORKTREE"
printf 'Role:             %s\n' "$ROLE"
printf 'Package version:  %s\n' "$PACKAGE_VERSION"
printf 'Build entrypoint: %s\n' "$BUILD_ENTRYPOINT"
printf 'Output root:      %s\n' "$OUTPUT_ROOT"
printf 'Pinned Go:        %s\n' "$SOURCE_WORKTREE/tool/go"

validation=(
  --control-worktree "$CONTROL_WORKTREE"
  --source-worktree "$SOURCE_WORKTREE"
  --manifest "$MANIFEST"
  --role "$ROLE"
)
if [ "$DRY_RUN" -eq 1 ]; then
  bash "$CONTROL_WORKTREE/scripts/release/validate-release.sh" "${validation[@]}" --fast
  release_pass "candidate build plan is valid."
  exit 0
fi

if [ "$CONFIRM_BUILD" -ne 1 ]; then
  release_fail "--confirm-build is required for a candidate build"
  exit 2
fi

bash "$CONTROL_WORKTREE/scripts/release/validate-release.sh" "${validation[@]}" --round-trip

# Reserve an owner-only directory atomically before passing a fresh child path
# to either build helper, including the immutable r2 helper that clears its
# supplied output argument.
mkdir -m 0700 -- "$OUTPUT_ROOT"
BUILD_ROOT="$OUTPUT_ROOT/.build"
if [ "$ROLE" = candidate ]; then
  bash "$BUILD_ENTRYPOINT" "$BUILD_ROOT"
else
  TS_VERSION_OVERRIDE="$PACKAGE_VERSION" bash "$BUILD_ENTRYPOINT" "$BUILD_ROOT"
fi

shopt -s nullglob dotglob
mv -- "$BUILD_ROOT"/* "$OUTPUT_ROOT/"
rmdir -- "$BUILD_ROOT"

printf '\n=== Static candidate SPK inspection ===\n'
sideload_spks=("$OUTPUT_ROOT/sideload/"*.spk)
reference_spks=("$OUTPUT_ROOT/package-center-reference/"*.spk)
if [ "${#sideload_spks[@]}" -ne 1 ] || [ "${#reference_spks[@]}" -ne 1 ]; then
  release_fail "expected one SPK in each package role directory"
  exit 1
fi

for spk in "${sideload_spks[0]}" "${reference_spks[0]}"; do
  if [ ! -f "$spk" ] || [ -L "$spk" ]; then
    release_fail "SPK is not a regular file: $spk"
    exit 1
  fi
done

inspect_args=(--control-worktree "$CONTROL_WORKTREE" --manifest "$MANIFEST")
bash "$SPK_INSPECTOR" "${inspect_args[@]}" --spk "${sideload_spks[0]}"

if [ "$ROLE" = candidate ]; then
  bash "$SPK_INSPECTOR" "${inspect_args[@]}" --spk "${reference_spks[0]}" \
    --artifact-role package-center-reference
else
  # Historical accepted manifests bind the sideload directly. The companion
  # reference is independently pinned in the retained release asset ledger.
  evidence="$(release_manifest_get "$MANIFEST" paths.evidence)"
  ledger="$(release_resolve_path "$CONTROL_WORKTREE" "$evidence/release-assets.tsv")"
  reference_name="$(basename "${reference_spks[0]}")"
  reference_sha="$(awk -F '\t' -v name="$reference_name" \
    '$1 == "package-center-reference" && $2 == name {print $3}' "$ledger")"
  if [[ ! "$reference_sha" =~ ^[0-9a-f]{64}$ ]]; then
    release_fail "reference filename is absent or ambiguous in the release asset ledger"
    exit 1
  fi
  (
    cd "$OUTPUT_ROOT/package-center-reference"
    printf '%s  %s\n' "$reference_sha" "$reference_name" | sha256sum -c -
  )
fi

spk_files=("${sideload_spks[0]}" "${reference_spks[0]}")
CHECKSUM_FILE="${OUTPUT_ROOT}/candidate-SHA256SUMS"

(
  cd \
    "$OUTPUT_ROOT" &&
    sha256sum \
      "${spk_files[@]#"$OUTPUT_ROOT"/}"
) > "$CHECKSUM_FILE"

python3 \
  - \
  "$MANIFEST" \
  "$SOURCE_WORKTREE" \
  "$OUTPUT_ROOT" \
  "$CHECKSUM_FILE" << 'PY'
import json
import sys
from datetime import datetime, timezone
from pathlib import Path
import subprocess

manifest_path = Path(sys.argv[1])
source = Path(sys.argv[2])
output = Path(sys.argv[3])
checksums = Path(sys.argv[4])

manifest = json.loads(manifest_path.read_text(encoding="utf-8"))

metadata = {
    "schema_version": 1,
    "created_at_utc": datetime.now(timezone.utc).isoformat(),
    "source_commit": subprocess.check_output(
        ["git", "-C", str(source), "rev-parse", "HEAD"],
        text=True,
    ).strip(),
    "source_tree": subprocess.check_output(
        ["git", "-C", str(source), "rev-parse", "HEAD^{tree}"],
        text=True,
    ).strip(),
    "pinned_go_version": subprocess.check_output(
        [str(source / "tool/go"), "version"],
        text=True,
    ).strip(),
    "package": manifest["package"],
    "checksums_file": checksums.name,
}

(output / "candidate-build-metadata.json").write_text(
    json.dumps(metadata, indent=2, sort_keys=True) + "\n",
    encoding="utf-8",
)
PY

release_pass "candidate build completed and checksums were recorded."
release_notice "no package was installed, published or transferred to DSM."
