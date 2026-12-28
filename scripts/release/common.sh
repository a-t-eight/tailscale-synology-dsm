#!/usr/bin/env bash

release_fail() {
  printf 'FAIL: %s\n' "$1" >&2
}

release_pass() {
  printf 'PASS: %s\n' "$1"
}

release_notice() {
  printf 'NOTICE: %s\n' "$1"
}

release_clean_git() {
  (
    variable=""

    while IFS= read -r variable; do
      unset "$variable"
    done < <(
      git \
        rev-parse \
        --local-env-vars
    )

    command \
      git \
      "$@"
  )
}

release_require_command() {
  command_name="$1"

  if command \
    -v \
    "$command_name" \
    > /dev/null \
    2>&1; then
    return 0
  fi

  release_fail "required command is unavailable: ${command_name}"
  return 1
}

release_require_worktree() {
  worktree="$1"

  if [ -d "$worktree/.git" ] ||
    [ -f "$worktree/.git" ]; then
    return 0
  fi

  release_fail "path is not a Git worktree: ${worktree}"
  return 1
}

release_require_clean_worktree() {
  worktree="$1"

  status="$(
    release_clean_git \
      -C "$worktree" \
      status \
      --short \
      --untracked-files=all
  )"

  if [ -z "$status" ]; then
    return 0
  fi

  printf 'Observed status for %s:\n%s\n' \
    "$worktree" \
    "$status" \
    >&2

  release_fail "worktree is not clean: ${worktree}"
  return 1
}

release_manifest_get() {
  manifest="$1"
  expression="$2"

  python3 \
    - "$manifest" "$expression" << 'PY'
import json
import sys
from pathlib import Path

manifest = Path(sys.argv[1])
expression = sys.argv[2]
data = json.loads(manifest.read_text(encoding="utf-8"))

value = data

for part in expression.split("."):
    if not isinstance(value, dict) or part not in value:
        raise SystemExit(f"manifest field is absent: {expression}")
    value = value[part]

if isinstance(value, (dict, list)):
    print(json.dumps(value, separators=(",", ":")))
elif isinstance(value, bool):
    print("true" if value else "false")
else:
    print(value)
PY
}

release_manifest_array() {
  manifest="$1"
  expression="$2"

  python3 \
    - "$manifest" "$expression" << 'PY'
import json
import sys
from pathlib import Path

data = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
value = data

for part in sys.argv[2].split("."):
    if not isinstance(value, dict) or part not in value:
        raise SystemExit(f"manifest field is absent: {sys.argv[2]}")
    value = value[part]

if not isinstance(value, list):
    raise SystemExit(f"manifest field is not an array: {sys.argv[2]}")

for item in value:
    if not isinstance(item, (str, int, float)):
        raise SystemExit(f"manifest array contains a complex value: {sys.argv[2]}")
    print(item)
PY
}

release_validate_manifest() {
  manifest="$1"

  python3 \
    - "$manifest" << 'PY'
from __future__ import annotations

import json
import re
import sys
from pathlib import Path, PurePosixPath

path = Path(sys.argv[1])
data = json.loads(path.read_text(encoding="utf-8"))

required = (
    "control.repository",
    "control.branch",
    "control.governance_baseline_commit",
    "upstream.repository",
    "upstream.tag",
    "upstream.commit",
    "downstream.revision",
    "downstream.release_commit",
    "downstream.release_tree",
    "package.version",
    "package.build_number",
    "package.full_version",
    "package.architecture",
    "package.filename",
    "package.sha256",
    "synology.minimum_dsm",
    "synology.architectures",
    "branches.work",
    "branches.release",
    "tags.release",
    "paths.patch_series",
    "paths.build_entrypoint",
    "paths.build_output",
    "paths.evidence",
    "paths.release_record",
    "validation.go_packages",
    "validation.patch_series_format",
    "validation.patch_apply_files",
    "validation.patch_reference_files",
    "validation.accepted_legacy_no_signoff_commits",
    "safety.allow_stable_publication",
    "safety.allow_production_install",
    "safety.allow_root_bootstrap",
    "safety.allow_firewall_mutation",
    "safety.allow_reboot",
)


def get(expression: str):
    value = data

    for part in expression.split("."):
        if not isinstance(value, dict) or part not in value:
            raise SystemExit(f"required manifest field is absent: {expression}")
        value = value[part]

    return value


for expression in required:
    get(expression)

if data.get("schema_version") != 1:
    raise SystemExit("unsupported release manifest schema version")

for field in ("control.repository", "upstream.repository"):
    value = str(get(field))

    if not re.fullmatch(
        r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+",
        value,
    ):
        raise SystemExit(
            f"{field} does not use a safe owner/repository form"
        )

sha_fields = (
    "control.governance_baseline_commit",
    "upstream.commit",
    "downstream.release_commit",
    "downstream.release_tree",
    "package.sha256",
)

for field in sha_fields:
    value = str(get(field))
    if not re.fullmatch(r"[0-9a-f]{40}", value) and field != "package.sha256":
        raise SystemExit(f"{field} is not a full lowercase Git SHA")
    if field == "package.sha256" and not re.fullmatch(r"[0-9a-f]{64}", value):
        raise SystemExit("package.sha256 is not a lowercase SHA-256")

if not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?", get("upstream.tag")):
    raise SystemExit("upstream.tag does not use the required explicit tag form")

if not re.fullmatch(r"r[1-9][0-9]*", get("downstream.revision")):
    raise SystemExit("downstream.revision does not use rN form")

if not get("branches.work").startswith("work/"):
    raise SystemExit("branches.work does not use the work/ namespace")

if not get("branches.release").startswith("release/"):
    raise SystemExit("branches.release does not use the release/ namespace")

if not get("tags.release").startswith("release/"):
    raise SystemExit("tags.release does not use the release/ namespace")

for field in (
    "paths.patch_series",
    "paths.build_entrypoint",
    "paths.build_output",
    "paths.evidence",
    "paths.release_record",
):
    value = str(get(field))
    pure = PurePosixPath(value)

    if pure.is_absolute() or ".." in pure.parts or value in ("", "."):
        raise SystemExit(f"{field} is not a safe repository-relative path")

    if "__" in value:
        raise SystemExit(f"{field} contains an unresolved placeholder")

if get("package.filename") != (
    f"tailscale-{get('package.architecture')}-"
    f"{get('package.full_version')}-dsm7.spk"
):
    raise SystemExit("package filename does not match package identity")

for field in (
    "safety.allow_stable_publication",
    "safety.allow_production_install",
    "safety.allow_root_bootstrap",
    "safety.allow_firewall_mutation",
    "safety.allow_reboot",
):
    if get(field) is not False:
        raise SystemExit(f"unsafe manifest setting must remain false: {field}")

packages = get("validation.go_packages")

if not isinstance(packages, list) or not packages:
    raise SystemExit("validation.go_packages must contain at least one package")

for package in packages:
    if not isinstance(package, str) or not package.startswith("./"):
        raise SystemExit("validation.go_packages contains an invalid package")

patch_format = get("validation.patch_series_format")

if patch_format not in ("mail", "raw-diff"):
    raise SystemExit(
        "validation.patch_series_format must be mail or raw-diff"
    )

apply_files = get("validation.patch_apply_files")
reference_files = get("validation.patch_reference_files")

if not isinstance(apply_files, list) or not apply_files:
    raise SystemExit(
        "validation.patch_apply_files must be a non-empty array"
    )

if not isinstance(reference_files, list):
    raise SystemExit(
        "validation.patch_reference_files must be an array"
    )

all_patch_files = apply_files + reference_files

if len(all_patch_files) != len(set(all_patch_files)):
    raise SystemExit("declared patch filenames contain duplicates")

for patch_name in all_patch_files:
    if (
        not isinstance(patch_name, str)
        or "/" in patch_name
        or patch_name in ("", ".", "..")
        or not patch_name.endswith(".patch")
    ):
        raise SystemExit(
            "declared patch filename is not a safe direct .patch file"
        )

if patch_format == "mail" and reference_files:
    raise SystemExit(
        "mail patch series must not declare reference-only patches"
    )

legacy_commits = get(
    "validation.accepted_legacy_no_signoff_commits"
)

if not isinstance(legacy_commits, list):
    raise SystemExit(
        "validation.accepted_legacy_no_signoff_commits must be an array"
    )

if len(legacy_commits) != len(set(legacy_commits)):
    raise SystemExit(
        "validation.accepted_legacy_no_signoff_commits contains duplicates"
    )

for commit in legacy_commits:
    if not isinstance(commit, str) or not re.fullmatch(
        r"[0-9a-f]{40}", commit
    ):
        raise SystemExit(
            "accepted legacy no-signoff list contains an invalid commit"
        )

print("PASS: release manifest schema and safety policy are valid.")
PY
}

release_resolve_path() {
  root="$1"
  relative="$2"

  python3 \
    - "$root" "$relative" << 'PY'
import sys
from pathlib import Path

root = Path(sys.argv[1]).resolve()
target = (root / sys.argv[2]).resolve()

if target != root and root not in target.parents:
    raise SystemExit("resolved path escapes the supplied root")

print(target)
PY
}

release_count_matching_signoff() {
  worktree="$1"
  commit="$2"

  expected="Signed-off-by: $(
    release_clean_git \
      -C "$worktree" \
      show \
      -s \
      --format='%an <%ae>' \
      "$commit"
  )"

  release_clean_git \
    -C "$worktree" \
    show \
    -s \
    --format='%B' \
    "$commit" |
    grep \
      -Fxc \
      "$expected" ||
    true
}

release_validate_patch_inventory() {
  manifest="$1"
  patch_root="$2"

  python3 \
    - "$manifest" "$patch_root" << 'PY'
import json
import sys
from pathlib import Path

manifest = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
root = Path(sys.argv[2]).resolve()
validation = manifest["validation"]

apply_files = validation["patch_apply_files"]
reference_files = validation["patch_reference_files"]
expected = sorted(apply_files + reference_files)
observed = sorted(path.name for path in root.glob("*.patch") if path.is_file())

if observed != expected:
    print(f"Expected direct patch files: {expected}")
    print(f"Observed direct patch files: {observed}")
    raise SystemExit("direct patch inventory differs from the manifest")

for patch_name in expected:
    path = (root / patch_name).resolve()
    if path.parent != root or not path.is_file():
        raise SystemExit(f"declared patch file is unavailable: {patch_name}")

print(f"Patch apply files:     {len(apply_files)}")
print(f"Patch reference files: {len(reference_files)}")
print("PASS: direct patch inventory matches the manifest roles.")
PY
}

release_patch_paths() {
  manifest="$1"
  patch_root="$2"
  expression="$3"

  while IFS= read -r patch_name; do
    [ -n "$patch_name" ] || continue
    resolved="$(release_resolve_path "$patch_root" "$patch_name")"

    if [ "$(dirname "$resolved")" != "$(cd "$patch_root" && pwd)" ]; then
      release_fail "declared patch is not directly under the patch root"
      return 1
    fi

    printf '%s\n' "$resolved"
  done < <(
    release_manifest_array "$manifest" "$expression"
  )
}

release_check_reference_patches_forward() {
  target_worktree="$1"
  manifest="$2"
  patch_root="$3"

  mapfile -t reference_patches < <(
    release_patch_paths "$manifest" "$patch_root" validation.patch_reference_files
  )

  if [ "${#reference_patches[@]}" -eq 0 ]; then
    release_notice "no reference-only patches are declared."
    return 0
  fi

  for patch_file in "${reference_patches[@]}"; do
    printf 'Checking reference patch against upstream: %s\n' "$(basename "$patch_file")"
    release_clean_git -C "$target_worktree" apply --check "$patch_file" || return 1
  done

  release_pass "reference patches apply independently to the upstream tree."
}

release_check_reference_patches_reverse() {
  target_worktree="$1"
  manifest="$2"
  patch_root="$3"

  mapfile -t reference_patches < <(
    release_patch_paths "$manifest" "$patch_root" validation.patch_reference_files
  )

  if [ "${#reference_patches[@]}" -eq 0 ]; then
    return 0
  fi

  for patch_file in "${reference_patches[@]}"; do
    printf 'Checking reference patch is contained in aggregate tree: %s\n' "$(basename "$patch_file")"
    release_clean_git -C "$target_worktree" apply --reverse --check "$patch_file" || return 1
  done

  release_pass "reference patches are contained in the aggregate result."
}

release_apply_patch_series() (
  target_worktree="$1"
  manifest="$2"
  patch_root="$3"
  application_mode="$4"

  case "$application_mode" in
    worktree | round-trip) ;;
    *)
      release_fail "unsupported patch application mode: ${application_mode}"
      exit 2
      ;;
  esac

  release_validate_patch_inventory "$manifest" "$patch_root" || exit 1
  patch_format="$(release_manifest_get "$manifest" validation.patch_series_format)"

  mapfile -t patch_files < <(
    release_patch_paths "$manifest" "$patch_root" validation.patch_apply_files
  )

  printf 'Patch series format: %s\n' "$patch_format"
  printf 'Applied patch count: %s\n' "${#patch_files[@]}"

  case "$patch_format" in
    raw-diff)
      for patch_file in "${patch_files[@]}"; do
        printf 'Applying aggregate raw diff: %s\n' "$(basename "$patch_file")"

        if [ "$application_mode" = "round-trip" ]; then
          release_replay_git -C "$target_worktree" apply --check --index "$patch_file" || exit 1
          release_replay_git -C "$target_worktree" apply --index "$patch_file" || exit 1
        else
          release_replay_git -C "$target_worktree" apply --check "$patch_file" || exit 1
          release_replay_git -C "$target_worktree" apply "$patch_file" || exit 1
        fi
      done
      ;;
    mail)
      release_replay_git \
        -c \
        commit.gpgsign=false \
        -c \
        user.name='Tailscale Synology release validator' \
        -c \
        user.email='validator@localhost.invalid' \
        -C "$target_worktree" \
        am \
        --3way \
        "${patch_files[@]}"
      apply_rc=$?
      if [ "$apply_rc" -ne 0 ]; then
        release_replay_git -C "$target_worktree" am --abort > /dev/null 2>&1 || true
        exit "$apply_rc"
      fi
      ;;
    *)
      release_fail "unsupported manifest patch format: ${patch_format}"
      exit 1
      ;;
  esac
)

LEGACY_CANDIDATE_INPUT_SHA256=a94b7d537e300df8858285b9baaad75362fd6668f9dd0f5b3ab8daa43a31c9cd
LEGACY_CANDIDATE_RESULT_SHA256=834c233425f9c01c6d35b202ad3b7309cdf2418bd60a93b4c2578b7deb7972c2

release_validate_upstream_tag_pin() {
  local manifest="$1" repository tag commit tag_object
  repository="$(release_manifest_get "$manifest" upstream.repository)" || return 1
  tag="$(release_manifest_get "$manifest" upstream.tag)" || return 1
  commit="$(release_manifest_get "$manifest" upstream.commit)" || return 1
  tag_object="$(release_manifest_get "$manifest" upstream.tag_object)" || return 1

  if [ "$repository" != tailscale/tailscale ] || [ "$tag" != v1.106.7 ]; then
    release_fail "no pinned tag evidence for the declared repository and tag"
    return 1
  fi
  if [ "$tag_object" != 6e0a772fa5d9d98389f6d118a464d6e7a571eb9d ]; then
    release_fail "manifest upstream tag object differs from the pin"
    return 1
  fi
  if [ "$commit" != d2641f8fb86254fe12d145ff57e6846603ef0257 ]; then
    release_fail "manifest upstream commit differs from the pin"
    return 1
  fi

  printf '%s\t%s\t%s\n' "$tag" "$commit" "$tag_object"
}

release_legacy_candidate_input() {
  local checksum
  checksum="$(sha256sum -- "$1")" || return 1
  [ "${checksum%% *}" = "$LEGACY_CANDIDATE_INPUT_SHA256" ]
}

release_validate_candidate_input() {
  local legacy=false
  if release_legacy_candidate_input "$1"; then
    legacy=true
  fi
  python3 - "$1" "$2" "$legacy" << 'PY'
import json
import re
import sys
from pathlib import Path

try:
    candidate, accepted = [
        json.loads(Path(path).read_text(encoding="utf-8")) for path in sys.argv[1:3]
    ]
    upstream = candidate["upstream"]
    baseline = candidate["baseline"]
    tag = upstream["tag"]
    revision = candidate["downstream"]["revision"]
    packages = candidate["validation"]["go_packages"]

    if candidate["schema_version"] != 1 or candidate["status"] != "unaccepted":
        raise ValueError("expected unaccepted candidate input schema version 1")
    if upstream["repository"] != accepted["upstream"]["repository"]:
        raise ValueError("candidate upstream repository differs from the accepted baseline")
    if not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?", tag):
        raise ValueError("candidate requires an explicit upstream version tag")
    if not re.fullmatch(r"[0-9a-f]{40}", upstream["commit"]):
        raise ValueError("candidate requires a full upstream Git SHA")
    if tag == accepted["upstream"]["tag"] or upstream["commit"] == accepted["upstream"]["commit"]:
        raise ValueError("version preparation requires a new upstream")
    if baseline != {
        "upstream_commit": accepted["upstream"]["commit"],
        "release_commit": accepted["downstream"]["release_commit"],
        "release_tree": accepted["downstream"]["release_tree"],
    }:
        raise ValueError("candidate baseline differs from the accepted release")
    if not re.fullmatch(r"r[1-9][0-9]*", revision):
        raise ValueError("candidate requires a downstream revision in rN form")

    if sys.argv[3] != "true":
        if not re.fullmatch(r"[0-9a-f]{40}", upstream.get("tag_object", "")):
            raise ValueError("new candidate requires a full annotated upstream tag object SHA")

        source_base = candidate.get("source_base")
        revision_number = int(revision[1:])
        if revision_number > 1:
            expected_base = f"{tag}-r{revision_number - 1}"
            if not isinstance(source_base, dict) or set(source_base) != {"candidate", "commit", "tree"}:
                raise ValueError("later candidate revision requires a pinned preceding candidate")
            if source_base["candidate"] != expected_base or any(
                not re.fullmatch(r"[0-9a-f]{40}", source_base[field]) for field in ("commit", "tree")
            ):
                raise ValueError("candidate source base does not pin the preceding revision")
        elif source_base is not None:
            raise ValueError("initial candidate revision cannot declare a preceding candidate")

        version = tag.removeprefix("v")
        match = re.fullmatch(r"([0-9]+)\.([0-9]+)\.([0-9]+)", version)
        if match is None:
            raise ValueError("candidate package numbering requires a stable upstream version")
        major, minor, patch = map(int, match.groups())
        if (not 1 <= major <= 10 or not 0 <= minor <= 998 or minor % 2
            or not 0 <= patch <= 99 or not 1 <= revision_number <= 9):
            raise ValueError("candidate version falls outside the approved DSM build number range")
        offset = (major - 1) * 1_000_000 + minor * 1_000 + 100 + 9 * patch + revision_number - 1
        expected_package = {
            "version": version,
            "architecture": "x86_64",
            "build_number": str(700_000_000 + offset),
            "package_center_build_number": str(720_000_000 + offset),
        }
        if candidate.get("package") != expected_package:
            raise ValueError("candidate package identities differ from the approved numbering")

    identity = f"{tag}-{revision}"
    if candidate["branches"] != {
        "work": f"work/{identity}-synology",
        "release": f"release/{identity}-synology",
    }:
        raise ValueError("candidate branch names do not match its identity")
    if candidate["paths"] != {
        "patch_series": f"patches/{identity}",
        "evidence": f"tests/releases/{identity}",
    }:
        raise ValueError("candidate paths do not match its identity")
    if not isinstance(packages, list) or not packages or any(
        not isinstance(package, str)
        or not re.fullmatch(r"\./[A-Za-z0-9_/-]+(?:/\.\.\.)?", package)
        for package in packages
    ):
        raise ValueError("candidate requires safe Go package patterns")
except (OSError, KeyError, TypeError, ValueError) as error:
    raise SystemExit(f"FAIL: candidate inputs: {error}") from None
PY
}

release_validate_candidate_result() {
  candidate_result="$1"
  candidate_control="$2"
  candidate_tag="$(release_manifest_get "$candidate_result" upstream.tag)" || return 1
  candidate_revision="$(release_manifest_get "$candidate_result" downstream.revision)" || return 1
  candidate_input="$candidate_control/release/candidates/$candidate_tag-$candidate_revision.yaml"
  accepted_input="$candidate_control/release/manifest.yaml"

  release_validate_candidate_input "$candidate_input" "$accepted_input" || return 1

  if release_legacy_candidate_input "$candidate_input"; then
    legacy_candidate_checksum="$(sha256sum -- "$candidate_result")" || return 1
    if [ "${legacy_candidate_checksum%% *}" != "$LEGACY_CANDIDATE_RESULT_SHA256" ]; then
      release_fail "historical v1.106.7-r1 result differs from its frozen identity"
      return 1
    fi
  fi

  python3 - "$candidate_result" "$candidate_input" "$accepted_input" << 'PY'
import json
import re
import sys
from pathlib import Path

result, candidate, accepted = [json.loads(Path(path).read_text()) for path in sys.argv[1:]]
if result.get("status") != "unaccepted":
    raise SystemExit("FAIL: candidate result must have unaccepted status")
for field in ("repository", "tag", "commit"):
    if result["upstream"][field] != candidate["upstream"][field]:
        raise SystemExit(f"FAIL: candidate result upstream {field} differs from the pinned input")
if "tag_object" in candidate["upstream"] and result["upstream"].get("tag_object") != candidate["upstream"]["tag_object"]:
    raise SystemExit("FAIL: candidate result annotated tag object differs from the pinned input")
if result.get("source_base") != candidate.get("source_base"):
    raise SystemExit("FAIL: candidate result source base differs from the pinned input")
if "package" in candidate:
    package = result["package"]
    expected = candidate["package"]
    version = expected["version"]
    architecture = expected["architecture"]
    build = expected["build_number"]
    reference_build = expected["package_center_build_number"]
    expected_sideload = f"tailscale-{architecture}-{version}-{build}-dsm7.spk"
    expected_reference = f"tailscale-{architecture}-{version}-{reference_build}-dsm7-2.spk"
    for field, value in {
        "identifier": "Tailscale",
        "version": version,
        "architecture": architecture,
        "build_number": build,
        "full_version": f"{version}-{build}",
        "filename": expected_sideload,
    }.items():
        if package[field] != value:
            raise SystemExit(f"FAIL: candidate sideload package {field} differs from the pinned input")
    artifacts = package.get("artifacts")
    if not isinstance(artifacts, dict) or set(artifacts) != {"sideload", "package_center_reference"}:
        raise SystemExit("FAIL: candidate must bind exactly the sideload and Package Center reference roles")
    if artifacts["sideload"] != {"filename": expected_sideload, "sha256": package["sha256"]}:
        raise SystemExit("FAIL: candidate sideload role differs from its package identity")
    reference = artifacts["package_center_reference"]
    if (not isinstance(reference, dict)
        or reference.get("build_number") != reference_build
        or reference.get("full_version") != f"{version}-{reference_build}"
        or reference.get("filename") != expected_reference
        or not re.fullmatch(r"[0-9a-f]{64}", reference.get("sha256", ""))
        or reference.get("sha256") == package["sha256"]):
        raise SystemExit("FAIL: candidate Package Center reference differs from the pinned input")
if result["branches"] != candidate["branches"]:
    raise SystemExit("FAIL: candidate result branches differ from the pinned input")
for field in ("patch_series", "evidence"):
    if result["paths"][field] != candidate["paths"][field]:
        raise SystemExit(f"FAIL: candidate result {field} differs from the pinned input")
if result["validation"]["go_packages"] != candidate["validation"]["go_packages"]:
    raise SystemExit("FAIL: candidate Go package list differs from the pinned input")
if result["control"] != accepted["control"]:
    raise SystemExit("FAIL: candidate control identity differs from the accepted baseline")
for field, expected in accepted["validation"].items():
    if field.startswith("ssh_") and result["validation"].get(field) != expected:
        raise SystemExit(f"FAIL: candidate may not replace the accepted signer trust: {field}")
validation = result["validation"]
if (validation["patch_series_format"] != "mail"
    or validation["accepted_legacy_no_signoff_commits"]
    or validation["patch_reference_files"]):
    raise SystemExit("FAIL: candidate requires generated mail patches with no legacy exceptions")
print("PASS: candidate release identity matches pinned inputs and accepted signer trust.")
PY
}

release_validate_candidate_patch_commits() {
  local manifest="$1" patch_root="$2" source="$3" upstream="$4" head="$5"
  local expected_commits
  expected_commits="$(release_clean_git -C "$source" rev-list --reverse "$upstream..$head")" || return 1
  python3 - "$manifest" "$patch_root" "$expected_commits" << 'PY'
import hashlib
import json
import sys
from pathlib import Path

manifest = json.loads(Path(sys.argv[1]).read_text())
patch_root = Path(sys.argv[2])
commits = sys.argv[3].splitlines()
patch_names = manifest["validation"]["patch_apply_files"]
series = (patch_root / "series").read_text().splitlines()

if series != patch_names or len(series) != len(commits):
    raise SystemExit("FAIL: candidate series and source commit counts or order differ")

checksums = []
for filename, commit in zip(series, commits, strict=True):
    patch = (patch_root / filename).read_bytes()
    if patch.split(b"\n", 1)[0] != f"From {commit} Mon Sep 17 00:00:00 2001".encode():
        raise SystemExit(f"FAIL: patch {filename} does not identify source commit {commit}")
    checksums.append(f"{hashlib.sha256(patch).hexdigest()}  {filename}")

# A leading ./ is equivalent to the direct filename under the patch directory.
actual = [(line.replace("  ./", "  ", 1)) for line in (patch_root / "SHA256SUMS").read_text().splitlines()]
if actual != checksums:
    raise SystemExit("FAIL: candidate patch checksum manifest differs from signed patch inventory")

print("PASS: candidate patch series and checksums match the ordered source commits.")
PY
}

release_replay_git() {
  GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
    release_clean_git \
    -c core.hooksPath=/dev/null \
    -c core.autocrlf=false \
    -c rerere.enabled=false \
    "$@"
}

release_validate_candidate_evidence() {
  python3 - "$1" << 'PY'
import hashlib
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
checksum_file = root / "SHA256SUMS"
files = {}
for path in root.rglob("*"):
    if path.is_symlink():
        raise SystemExit("FAIL: candidate evidence contains a symbolic link")
    if path.is_file() and path != checksum_file:
        relative = path.relative_to(root).as_posix()
        files[relative] = path

entries = {}
for line in checksum_file.read_text().splitlines():
    match = re.fullmatch(r"([0-9a-f]{64})  (?:\./)?(.+)", line)
    if match is None:
        raise SystemExit("FAIL: invalid candidate evidence SHA256SUMS entry")
    digest, relative = match.groups()
    if relative not in files or relative in entries:
        raise SystemExit(f"FAIL: unexpected or duplicate candidate evidence path: {relative}")
    entries[relative] = digest

if entries.keys() != files.keys() or not entries:
    raise SystemExit("FAIL: SHA256SUMS does not cover the complete candidate evidence tree")
for relative, digest in entries.items():
    with files[relative].open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != digest:
            raise SystemExit(f"FAIL: candidate evidence checksum differs: {relative}")
print("PASS: candidate evidence matches SHA256SUMS.")
PY
}

release_candidate_predecessor_manifest() {
  local control="$1" candidate="$2" predecessor previous_commit previous_tree
  predecessor="$(release_manifest_get "$candidate" source_base.candidate 2> /dev/null || true)"
  if [ -z "$predecessor" ]; then
    return 0
  fi

  local previous_manifest="$control/tests/releases/$predecessor/release-identity.yaml"
  release_validate_manifest "$previous_manifest" > /dev/null || return 1
  release_validate_candidate_result "$previous_manifest" "$control" > /dev/null || return 1
  previous_commit="$(release_manifest_get "$previous_manifest" downstream.release_commit)" || return 1
  previous_tree="$(release_manifest_get "$previous_manifest" downstream.release_tree)" || return 1
  if [ "$previous_commit" != "$(release_manifest_get "$candidate" source_base.commit)" ] ||
    [ "$previous_tree" != "$(release_manifest_get "$candidate" source_base.tree)" ]; then
    release_fail "candidate source base differs from the preceding sealed identity"
    return 1
  fi
  printf '%s\n' "$previous_manifest"
}
