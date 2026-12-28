#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
FIXTURE="$(mktemp -d)"
trap 'rm -rf -- "$FIXTURE"' EXIT
CONTROL="$FIXTURE/control"
R1=v1.106.7-r1
R2=v1.106.7-r2

# shellcheck source=scripts/release/common.sh
. "$ROOT/scripts/release/common.sh"

mkdir -p "$CONTROL/release/candidates" "$CONTROL/tests/releases/$R1"
cp "$ROOT/release/manifest.yaml" "$CONTROL/release/"
cp "$ROOT/release/candidates/"{"$R1","$R2"}.yaml "$CONTROL/release/candidates/"
cp "$ROOT/tests/releases/$R1/release-identity.yaml" "$CONTROL/tests/releases/$R1/"

python3 - "$CONTROL" "$FIXTURE" << 'PY'
import copy
import json
import sys
from pathlib import Path

control, fixtures = map(Path, sys.argv[1:])
r1 = "v1.106.7-r1"
r2 = "v1.106.7-r2"
legacy = control / "tests/releases" / r1 / "release-identity.yaml"
draft = json.loads((control / "release/candidates" / f"{r2}.yaml").read_text())

def write(filename, data):
    (fixtures / filename).write_text(json.dumps(data, indent=2) + "\n")

result = json.loads(legacy.read_text().replace(r1, r2))
result["downstream"].update(revision="r2", release_commit="1" * 40, release_tree="2" * 40)
result["source_base"] = draft["source_base"]
package = result["package"]
package["build_number"] = "700106164"
package["full_version"] = "1.106.7-700106164"
package["filename"] = "tailscale-x86_64-1.106.7-700106164-dsm7.spk"
package["artifacts"]["sideload"].update(filename=package["filename"])
package["artifacts"]["package_center_reference"].update(
    build_number="720106164",
    full_version="1.106.7-720106164",
    filename="tailscale-x86_64-1.106.7-720106164-dsm7-2.spk",
)
write("result.yaml", result)

for field, filename in (
    ("package", "input-no-package.yaml"),
    ("source_base", "input-no-predecessor.yaml"),
):
    malformed = copy.deepcopy(draft)
    del malformed[field]
    write(filename, malformed)

malformed = copy.deepcopy(draft)
del malformed["upstream"]["tag_object"]
write("input-no-tag-object.yaml", malformed)

malformed = copy.deepcopy(draft)
malformed["source_base"]["commit"] = "3" * 40
write("input-wrong-predecessor.yaml", malformed)

malformed = copy.deepcopy(result)
malformed["upstream"]["tag_object"] = "3" * 40
write("result-wrong-tag-object.yaml", malformed)

malformed = copy.deepcopy(result)
del malformed["source_base"]
write("result-no-predecessor.yaml", malformed)

malformed = copy.deepcopy(result)
malformed["package"]["version"] = "1.106.8"
write("result-wrong-version.yaml", malformed)

malformed = copy.deepcopy(result)
malformed["package"]["build_number"] = "700106008"
write("result-wrong-sideload-number.yaml", malformed)

malformed = copy.deepcopy(result)
roles = malformed["package"]["artifacts"]
roles["sideload"], roles["package_center_reference"] = roles["package_center_reference"], roles["sideload"]
write("result-swapped-roles.yaml", malformed)

malformed = copy.deepcopy(result)
malformed["package"]["artifacts"]["package_center_reference"]["build_number"] = "720106008"
write("result-wrong-reference-number.yaml", malformed)

malformed = copy.deepcopy(result)
malformed["package"]["artifacts"]["package_center_reference"]["sha256"] = malformed["package"]["sha256"]
write("result-duplicate-role-hash.yaml", malformed)

(fixtures / "legacy-result-modified.yaml").write_text(legacy.read_text() + "\n")
legacy_draft = control / "release/candidates" / f"{r1}.yaml"
(fixtures / "legacy-input-modified.yaml").write_text(legacy_draft.read_text() + "\n")
PY

expect_failure() {
  local diagnostic="$1"
  shift
  if "$@" > "$FIXTURE/failure.log" 2>&1 || ! grep -Fq "$diagnostic" "$FIXTURE/failure.log"; then
    cat "$FIXTURE/failure.log" >&2
    printf 'FAIL: expected %s\n' "$diagnostic" >&2
    exit 1
  fi
}

accepted="$CONTROL/release/manifest.yaml"
legacy="$CONTROL/tests/releases/$R1/release-identity.yaml"
release_validate_candidate_result "$legacy" "$CONTROL"
release_validate_candidate_result "$FIXTURE/result.yaml" "$CONTROL"
release_validate_upstream_tag_pin "$CONTROL/release/candidates/$R2.yaml" > /dev/null
test "$(release_candidate_predecessor_manifest "$CONTROL" "$FIXTURE/result.yaml")" = "$legacy"

expect_failure 'full annotated upstream tag object SHA' release_validate_candidate_input "$FIXTURE/input-no-tag-object.yaml" "$accepted"
expect_failure 'full annotated upstream tag object SHA' release_validate_candidate_input "$FIXTURE/legacy-input-modified.yaml" "$accepted"
expect_failure 'differs from its frozen identity' release_validate_candidate_result "$FIXTURE/legacy-result-modified.yaml" "$CONTROL"
expect_failure 'requires a pinned preceding candidate' release_validate_candidate_input "$FIXTURE/input-no-predecessor.yaml" "$accepted"
expect_failure 'differs from the preceding sealed identity' release_candidate_predecessor_manifest "$CONTROL" "$FIXTURE/input-wrong-predecessor.yaml"
expect_failure 'package identities differ' release_validate_candidate_input "$FIXTURE/input-no-package.yaml" "$accepted"
expect_failure 'annotated tag object differs' release_validate_candidate_result "$FIXTURE/result-wrong-tag-object.yaml" "$CONTROL"
expect_failure 'manifest upstream tag object differs' release_validate_upstream_tag_pin "$FIXTURE/result-wrong-tag-object.yaml"
expect_failure 'source base differs from the pinned input' release_validate_candidate_result "$FIXTURE/result-no-predecessor.yaml" "$CONTROL"
expect_failure 'sideload package version differs' release_validate_candidate_result "$FIXTURE/result-wrong-version.yaml" "$CONTROL"
expect_failure 'sideload package build_number differs' release_validate_candidate_result "$FIXTURE/result-wrong-sideload-number.yaml" "$CONTROL"
expect_failure 'sideload role differs' release_validate_candidate_result "$FIXTURE/result-swapped-roles.yaml" "$CONTROL"
expect_failure 'Package Center reference differs' release_validate_candidate_result "$FIXTURE/result-wrong-reference-number.yaml" "$CONTROL"
expect_failure 'Package Center reference differs' release_validate_candidate_result "$FIXTURE/result-duplicate-role-hash.yaml" "$CONTROL"

printf 'PASS: candidate pins bind the preceding revision, annotated tag, package versions and roles.\n'
