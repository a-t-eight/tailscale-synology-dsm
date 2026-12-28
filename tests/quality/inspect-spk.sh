#!/usr/bin/env bash
set -u

REPO_ROOT="$(
  cd \
    "$(dirname "${BASH_SOURCE[0]}")/../.." &&
    pwd
)"

INSPECTOR="${REPO_ROOT}/scripts/release/inspect-spk.sh"
MANIFEST="${REPO_ROOT}/release/manifest.yaml"

TEMP_ROOT=""
FAILURES=0

fail_check() {
  printf 'FAIL: %s\n' "$1"
  FAILURES=$((FAILURES + 1))
}

pass_check() {
  printf 'PASS: %s\n' "$1"
}

cleanup() {
  if [ -n "$TEMP_ROOT" ] &&
    [ -d "$TEMP_ROOT" ]; then
    rm \
      -rf \
      -- \
      "$TEMP_ROOT"
  fi
}

trap cleanup EXIT

if [ ! -x "$INSPECTOR" ]; then
  fail_check "SPK inspector is unavailable: ${INSPECTOR}"
fi

if [ ! -s "$MANIFEST" ]; then
  fail_check "release manifest is unavailable: ${MANIFEST}"
fi

if ! command \
  -v \
  python3 \
  > /dev/null \
  2>&1; then
  fail_check "python3 is unavailable"
fi

if [ "$FAILURES" -ne 0 ]; then
  echo "STOP: SPK inspector tests did not begin."
  exit 1
fi

TEMP_ROOT="$(
  mktemp \
    -d \
    "${TMPDIR:-/tmp}/tailscale-inspect-spk-tests.XXXXXX"
)"

python3 \
  - \
  "$MANIFEST" \
  "$TEMP_ROOT" << 'PY'
from __future__ import annotations

import copy
import hashlib
import io
import json
import sys
import tarfile
from pathlib import Path

accepted = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
root = Path(sys.argv[2])
root_manifest = "conf/root-payload.manifest"
script = b"#!/bin/sh\nexit 0\n"
safe_privilege = b'{"defaults":{"run-as":"package"}}\n'
root_privilege = b'{"defaults":{"run-as":"root"}}\n'


def add_bytes(archive: tarfile.TarFile, name: str, mode: int, data: bytes) -> None:
    member = tarfile.TarInfo(name=name)
    member.size = len(data)
    member.mode = mode
    archive.addfile(member, io.BytesIO(data))


def write_spk(
    target: Path,
    manifest: dict,
    full_version: str,
    *,
    hardened: bool,
    role: str,
    defect: str = "",
) -> None:
    target_files = {"bin/tailscale": (0o755, b"synthetic CLI\n")}
    privilege = safe_privilege
    if role == "package-center-reference":
        privilege = b'{"defaults":{"run-as":"package"},"username":"Tailscale"}\n'
    outer_files = {
        "conf/privilege": (0o644, privilege),
        "conf/resource": (0o644, b'{"usr-local-linker": {}}\n'),
        "scripts/start-stop-status": (0o644, script),
    }
    if hardened:
        target_files.update(
            {
                "bin/tailscale-synology-bootstrap": (0o755, script),
                "bin/tailscaled": (0o755, b"synthetic daemon\n"),
            }
        )
        outer_files.update(
            {
                "conf/PKG_DEPS": (0o644, b"[iptables-netfilter-extensions]\n"),
                "conf/privilege.bootstrap-package": (0o644, privilege),
                "conf/privilege.bootstrap-root": (0o644, root_privilege),
                "scripts/postupgrade": (0o644, script),
                "scripts/preupgrade": (0o644, script),
                "scripts/tailscale-netfilter-reconciler": (0o755, script),
                "scripts/tailscale-synology-bootstrap": (0o755, script),
            }
        )

        records = {
            f"target/{name}": (mode, data)
            for name, (mode, data) in target_files.items()
        }
        for name, (mode, data) in outer_files.items():
            if name not in {"conf/privilege", "conf/resource"}:
                records[name] = (0o755 if name.startswith("scripts/") else mode, data)

        if defect == "manifest-traversal":
            records["../escape"] = (0o755, script)
        if defect == "manifest-missing-record":
            del records["target/bin/tailscaled"]

        rows = [
            f"file {mode:04o} {hashlib.sha256(data).hexdigest()} {name}"
            for name, (mode, data) in sorted(records.items())
        ]
        if defect == "duplicate-record":
            rows.insert(1, rows[0])

        header = "tailscale-synology-root-payload-v1"
        if defect == "malformed-manifest":
            header = "tailscale-synology-root-payload-v0"
        if defect != "missing-manifest":
            data = ("\n".join([header, *rows]) + "\n").encode()
            outer_files[root_manifest] = (0o644, data)

    if defect == "hash-mismatch":
        target_files["bin/tailscaled"] = (0o755, b"modified daemon\n")
    if defect == "mode-mismatch":
        target_files["bin/tailscale"] = (0o644, b"synthetic CLI\n")
    if defect == "outer-mode-mismatch":
        outer_files["scripts/start-stop-status"] = (0o777, script)
    if defect == "missing-covered-file":
        del target_files["bin/tailscaled"]
    if defect == "extra-target-file":
        target_files["bin/unmanifested"] = (0o755, b"extra\n")
    if defect == "extra-outer-file":
        outer_files["scripts/unmanifested"] = (0o755, script)
    if defect == "invalid-json":
        outer_files["conf/privilege"] = (0o644, b"{invalid json\n")
    if defect == "privilege-mismatch":
        outer_files["conf/privilege"] = (0o644, root_privilege)
    if defect == "invalid-script":
        outer_files["scripts/start-stop-status"] = (0o644, b"#!/bin/sh\nif then\n")

    payload = io.BytesIO()
    with tarfile.open(fileobj=payload, mode="w:gz") as inner:
        for name, (mode, data) in target_files.items():
            add_bytes(inner, name, mode, data)

        if defect == "inner-traversal":
            add_bytes(inner, "../escape", 0o644, b"unsafe\n")
        if not hardened or defect == "inner-link":
            link = tarfile.TarInfo(name="bin/cli")
            link.type = tarfile.SYMTYPE
            link.linkname = "tailscale"
            inner.addfile(link)

    info = {
        "package": manifest["package"]["identifier"],
        "version": "0.0.0-0" if defect == "info-mismatch" else full_version,
        "arch": manifest["package"]["architecture"],
        "os_min_ver": manifest["synology"]["minimum_dsm"],
    }
    info_bytes = "".join(f'{field}="{value}"\n' for field, value in info.items()).encode()

    with tarfile.open(target, mode="w") as outer:
        add_bytes(outer, "INFO", 0o644, info_bytes)
        add_bytes(outer, "package.tgz", 0o644, payload.getvalue())
        for name, (mode, data) in outer_files.items():
            add_bytes(outer, name, mode, data)
        if defect == "outer-traversal":
            add_bytes(outer, "../escape", 0o644, b"unsafe\n")
        if defect == "duplicate-member":
            add_bytes(outer, "./INFO", 0o644, info_bytes)


def identity(version: str, build: str, arch: str, suffix: str) -> dict[str, str]:
    full_version = f"{version}-{build}"
    return {
        "filename": f"tailscale-{arch}-{full_version}-{suffix}.spk",
        "build_number": build,
        "full_version": full_version,
    }


cases = []


def add_case(
    label: str,
    expected: str,
    *,
    hardened: bool = False,
    role: str = "-",
    defect: str = "",
) -> None:
    candidate = copy.deepcopy(accepted)
    package = candidate["package"]
    directory = root / label
    directory.mkdir()
    is_reference = role == "package-center-reference"

    if hardened:
        version = "1.106.7"
        arch = package["architecture"]
        package["version"] = version
        package.update(identity(version, "700106007", arch, "dsm7"))
        reference = identity(version, "720106007", arch, "dsm7-2")
        candidate["validation"]["spk_required_members"].append(root_manifest)
        reference_path = directory / reference["filename"]
        write_spk(
            reference_path,
            candidate,
            reference["full_version"],
            hardened=True,
            role="package-center-reference",
            defect=defect if is_reference else "",
        )
        reference["sha256"] = hashlib.sha256(reference_path.read_bytes()).hexdigest()

    sideload_path = directory / package["filename"]
    write_spk(
        sideload_path,
        candidate,
        package["full_version"],
        hardened=hardened,
        role="sideload",
        defect="" if is_reference else defect,
    )
    package["sha256"] = hashlib.sha256(sideload_path.read_bytes()).hexdigest()
    fixture = sideload_path

    if hardened:
        package["artifacts"] = {
            "sideload": {field: package[field] for field in ("filename", "sha256")},
            "package_center_reference": reference,
        }
        if is_reference or defect == "wrong-role":
            fixture = reference_path
        if defect == "missing-reference":
            del package["artifacts"]["package_center_reference"]
        if defect == "invalid-reference-version":
            reference["full_version"] = "1.106.7-0"
        if defect == "inconsistent-sideload-digest":
            package["artifacts"]["sideload"]["sha256"] = "0" * 64
        if defect == "missing-artifacts":
            del package["artifacts"]

    if defect == "wrong-basename":
        fixture = fixture.rename(directory / "wrong-name.spk")
    if defect == "wrong-digest":
        with fixture.open("ab") as changed:
            changed.write(b"trailing mutation\n")

    manifest_path = directory / "manifest.json"
    manifest_path.write_text(json.dumps(candidate), encoding="utf-8")
    cases.append((label, role, str(fixture), str(manifest_path), expected))


add_case("legacy-sideload", "PASS")
for defect, diagnostic in [
    ("outer-traversal", "SPK archive contains path traversal"),
    ("duplicate-member", "SPK archive contains duplicate normalised member"),
    ("info-mismatch", "INFO version is"),
    ("inner-traversal", "package.tgz contains path traversal"),
    ("invalid-json", "configuration JSON is invalid for conf/privilege"),
    ("invalid-script", "lifecycle shell syntax failed for scripts/start-stop-status"),
    ("wrong-digest", "SPK SHA-256 does not match sideload artifact digest"),
]:
    add_case(f"legacy-{defect}", diagnostic, defect=defect)

add_case("legacy-reference-undeclared", "package.artifacts must declare", role="package-center-reference")
add_case("default-sideload", "PASS", hardened=True)
add_case("explicit-sideload", "PASS", hardened=True, role="sideload")
add_case("package-center-reference", "PASS", hardened=True, role="package-center-reference")
add_case("unsupported-role", "--artifact-role must be", hardened=True, role="unknown")

for defect, diagnostic in [
    ("wrong-basename", "SPK basename"),
    ("wrong-role", "does not match sideload artifact filename"),
    ("wrong-digest", "SPK SHA-256 does not match sideload artifact digest"),
    ("missing-reference", "package.artifacts.package_center_reference must be an object"),
    ("invalid-reference-version", "package-center-reference artifact full_version does not match"),
    ("inconsistent-sideload-digest", "sideload artifact sha256 does not match package metadata"),
    ("missing-artifacts", "package.artifacts must declare"),
    ("missing-manifest", "SPK is missing required members: conf/root-payload.manifest"),
    ("malformed-manifest", "root payload manifest header is invalid"),
    ("duplicate-record", "root payload manifest paths are not strictly sorted and unique"),
    ("manifest-traversal", "root payload manifest contains path traversal"),
    ("manifest-missing-record", "root payload manifest is missing required records"),
    ("hash-mismatch", "root payload SHA-256 mismatch for target/bin/tailscaled"),
    ("mode-mismatch", "root payload mode mismatch for target/bin/tailscale"),
    ("outer-mode-mismatch", "root payload mode mismatch for scripts/start-stop-status"),
    ("missing-covered-file", "root payload target coverage differs"),
    ("extra-target-file", "root payload target coverage differs"),
    ("extra-outer-file", "root payload outer coverage differs"),
    ("inner-link", "package.tgz contains a link member"),
    ("privilege-mismatch", "conf/privilege does not match the package-safe privilege template"),
]:
    add_case(f"sideload-{defect}", diagnostic, hardened=True, defect=defect)

for defect, diagnostic in [
    ("wrong-basename", "does not match package-center-reference artifact filename"),
    ("wrong-digest", "SPK SHA-256 does not match package-center-reference artifact digest"),
    ("info-mismatch", "INFO version is"),
    ("missing-manifest", "SPK is missing required members: conf/root-payload.manifest"),
    ("hash-mismatch", "root payload SHA-256 mismatch for target/bin/tailscaled"),
]:
    add_case(
        f"package-center-{defect}",
        diagnostic,
        hardened=True,
        role="package-center-reference",
        defect=defect,
    )

(root / "cases.tsv").write_text(
    "".join("\t".join(case) + "\n" for case in cases),
    encoding="utf-8",
)
PY

FIXTURE_RC=$?
printf 'Fixture generation status: %s\n' "$FIXTURE_RC"

if [ "$FIXTURE_RC" -ne 0 ]; then
  echo "STOP: synthetic SPK fixtures could not be generated."
  exit "$FIXTURE_RC"
fi

printf '=== Static SPK inspector synthetic tests ===\n'

while IFS=$'\t' read -r label role fixture fixture_manifest expected; do
  log="$TEMP_ROOT/$label.log"
  args=(
    --control-worktree "$REPO_ROOT"
    --manifest "$fixture_manifest"
    --spk "$fixture"
  )
  if [ "$role" != "-" ]; then
    args+=(--artifact-role "$role")
  fi

  bash "$INSPECTOR" "${args[@]}" > "$log" 2>&1
  actual=$?

  if [ "$expected" = PASS ] && [ "$actual" -eq 0 ]; then
    pass_check "$label fixture passed."
  elif [ "$expected" != PASS ] &&
    [ "$actual" -ne 0 ] &&
    grep -Fq -- "$expected" "$log"; then
    pass_check "$label fixture was rejected for its expected defect."
  else
    printf 'Inspector output for %s:\n' "$label"
    sed -n '1,240p' "$log"
    fail_check "$label fixture returned $actual with expected result $expected"
  fi
done < "$TEMP_ROOT/cases.tsv"

printf '\nSPK inspector test failures: %s\n' "$FAILURES"

if [ "$FAILURES" -eq 0 ]; then
  echo "PASS: valid synthetic SPKs passed and all malformed fixtures failed."
else
  echo "STOP: one or more static SPK inspector tests failed."
fi

exit "$FAILURES"
