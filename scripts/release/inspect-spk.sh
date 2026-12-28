#!/usr/bin/env bash
set -u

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

MANIFEST=""
SPK=""
ARTIFACT_ROLE="sideload"

usage() {
  cat << 'USAGE'
Usage:
  bash scripts/release/inspect-spk.sh \
    --spk /path/to/package.spk \
    [--control-worktree /path/to/control-worktree] \
    [--manifest /path/to/release/manifest.yaml] \
    [--artifact-role sideload|package-center-reference]

The inspector is static and non-installing. It does not source INFO, execute
package lifecycle scripts, invoke DSM tools or extract package content onto
the host filesystem.
USAGE
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --control-worktree)
      if [ "$#" -lt 2 ]; then
        release_fail "--control-worktree requires a path"
        exit 2
      fi

      CONTROL_WORKTREE="$2"
      shift
      ;;
    --manifest)
      if [ "$#" -lt 2 ]; then
        release_fail "--manifest requires a path"
        exit 2
      fi

      MANIFEST="$2"
      shift
      ;;
    --spk)
      if [ "$#" -lt 2 ]; then
        release_fail "--spk requires a path"
        exit 2
      fi

      SPK="$2"
      shift
      ;;
    --artifact-role)
      if [ "$#" -lt 2 ]; then
        release_fail "--artifact-role requires a role"
        exit 2
      fi

      ARTIFACT_ROLE="$2"
      shift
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

if [ -z "$SPK" ]; then
  release_fail "--spk is required"
  usage >&2
  exit 2
fi

if [ -z "$MANIFEST" ]; then
  MANIFEST="${CONTROL_WORKTREE}/release/manifest.yaml"
fi

case "$ARTIFACT_ROLE" in
  sideload | package-center-reference)
    ;;
  *)
    release_fail "--artifact-role must be sideload or package-center-reference"
    usage >&2
    exit 2
    ;;
esac

release_require_command bash || exit 1
release_require_command python3 || exit 1
release_require_worktree "$CONTROL_WORKTREE" || exit 1
release_validate_manifest "$MANIFEST" || exit 1

if [ ! -f "$SPK" ] ||
  [ ! -r "$SPK" ]; then
  release_fail "SPK is unavailable or unreadable: ${SPK}"
  exit 1
fi

printf '=== Static SPK inspection ===\n'
printf 'SPK:              %s\n' "$SPK"
printf 'Artifact role:    %s\n' "$ARTIFACT_ROLE"
printf 'Control worktree: %s\n' "$CONTROL_WORKTREE"
printf 'Manifest:         %s\n' "$MANIFEST"

python3 \
  - \
  "$SPK" \
  "$MANIFEST" \
  "$ARTIFACT_ROLE" << 'PY'
from __future__ import annotations

import hashlib
import io
import json
import re
import shlex
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path, PurePosixPath
from typing import BinaryIO

spk_path = Path(sys.argv[1]).expanduser()
manifest_path = Path(sys.argv[2]).expanduser().resolve()
artifact_role = sys.argv[3]
manifest = json.loads(manifest_path.read_text(encoding="utf-8"))


ROOT_PAYLOAD_HEADER = "tailscale-synology-root-payload-v1"
ROOT_PAYLOAD_MANIFEST = "conf/root-payload.manifest"

required_members = manifest["validation"]["spk_required_members"]
required_info_fields = manifest["validation"]["spk_required_info_fields"]

if not isinstance(required_members, list) or not required_members:
    raise SystemExit(
        "validation.spk_required_members must be a non-empty array"
    )

if not isinstance(required_info_fields, list) or not required_info_fields:
    raise SystemExit(
        "validation.spk_required_info_fields must be a non-empty array"
    )


def validate_artifact(identity: dict, role: str, dsm_suffix: str) -> None:
    required = ("filename", "sha256", "build_number", "full_version")
    for field in required:
        value = identity.get(field)
        if not isinstance(value, str) or not value:
            raise SystemExit(f"{role} artifact {field} must be a non-empty string")

    if not re.fullmatch(r"[0-9]+", identity["build_number"]):
        raise SystemExit(f"{role} artifact build_number is malformed")

    version = identity["full_version"]
    if (
        not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+-[0-9]+", version)
        or version != f"{package['version']}-{identity['build_number']}"
    ):
        raise SystemExit(
            f"{role} artifact full_version does not match version and build_number"
        )

    expected_filename = f"tailscale-{package['architecture']}-{version}-{dsm_suffix}.spk"
    if identity["filename"] != expected_filename:
        raise SystemExit(f"{role} artifact filename does not match package identity")

    if not re.fullmatch(r"[0-9a-f]{64}", identity["sha256"]):
        raise SystemExit(f"{role} artifact sha256 is malformed")


package = manifest["package"]
validate_artifact(package, "sideload", "dsm7")
selected_artifact = package

hardened_release = "artifacts" in package or ROOT_PAYLOAD_MANIFEST in required_members
if hardened_release or artifact_role == "package-center-reference":
    artifacts = package.get("artifacts")
    if not isinstance(artifacts, dict):
        raise SystemExit("package.artifacts must declare both hardened artifact roles")

    sideload = artifacts.get("sideload")
    if not isinstance(sideload, dict):
        raise SystemExit("package.artifacts.sideload must be an object")
    for field in ("filename", "sha256", "build_number", "full_version"):
        if field in ("filename", "sha256") or field in sideload:
            if sideload.get(field) != package[field]:
                raise SystemExit(f"sideload artifact {field} does not match package metadata")

    reference = artifacts.get("package_center_reference")
    if not isinstance(reference, dict):
        raise SystemExit("package.artifacts.package_center_reference must be an object")
    validate_artifact(reference, "package-center-reference", "dsm7-2")

    if artifact_role == "package-center-reference":
        selected_artifact = reference

if spk_path.name != selected_artifact["filename"]:
    raise SystemExit(
        f"SPK basename {spk_path.name!r} does not match {artifact_role} artifact "
        f"filename {selected_artifact['filename']!r}"
    )


def stream_sha256(handle: BinaryIO) -> str:
    digest = hashlib.sha256()
    for chunk in iter(lambda: handle.read(1024 * 1024), b""):
        digest.update(chunk)
    return digest.hexdigest()


def open_verified_spk(handle: BinaryIO) -> tarfile.TarFile:
    if stream_sha256(handle) != selected_artifact["sha256"]:
        raise SystemExit(f"SPK SHA-256 does not match {artifact_role} artifact digest")
    handle.seek(0)
    return tarfile.open(fileobj=handle, mode="r:*")


expected_info = {
    "package": package["identifier"],
    "version": selected_artifact["full_version"],
    "arch": package["architecture"],
    "os_min_ver": manifest["synology"]["minimum_dsm"],
}

ROOT_PAYLOAD_OUTER_MODES = {
    "conf/PKG_DEPS": 0o644,
    "conf/privilege.bootstrap-package": 0o644,
    "conf/privilege.bootstrap-root": 0o644,
    "scripts/postupgrade": 0o755,
    "scripts/preupgrade": 0o755,
    "scripts/start-stop-status": 0o755,
    "scripts/tailscale-netfilter-reconciler": 0o755,
    "scripts/tailscale-synology-bootstrap": 0o755,
}
ROOT_PAYLOAD_REQUIRED = {
    *ROOT_PAYLOAD_OUTER_MODES,
    "target/bin/tailscale",
    "target/bin/tailscale-synology-bootstrap",
    "target/bin/tailscaled",
}


def normalise_member(name: str, label: str) -> str:
    if not isinstance(name, str) or not name:
        raise SystemExit(f"{label} contains an empty member name")

    if "\x00" in name or "\\" in name:
        raise SystemExit(f"{label} contains an unsafe member name: {name!r}")

    pure = PurePosixPath(name)

    if pure.is_absolute() or ".." in pure.parts:
        raise SystemExit(f"{label} contains path traversal: {name!r}")

    parts = [part for part in pure.parts if part not in ("", ".")]

    return "/".join(parts)


def validate_link_target(
    member_name: str,
    link_name: str,
    label: str,
    hard_link: bool,
) -> None:
    if not link_name:
        raise SystemExit(f"{label} contains an empty link target: {member_name}")

    if "\\" in link_name:
        raise SystemExit(
            f"{label} contains an unsafe link target: {member_name} -> {link_name}"
        )

    link = PurePosixPath(link_name)

    if link.is_absolute():
        raise SystemExit(
            f"{label} contains an absolute link target: "
            f"{member_name} -> {link_name}"
        )

    if hard_link:
        candidate = link
    else:
        candidate = PurePosixPath(member_name).parent / link

    normalise_member(str(candidate), f"{label} link target")


def inventory_archive(
    handle: tarfile.TarFile,
    label: str,
    allow_links: bool,
    maximum_members: int,
    maximum_regular_bytes: int,
) -> dict[str, tarfile.TarInfo]:
    inventory: dict[str, tarfile.TarInfo] = {}
    regular_bytes = 0

    members = handle.getmembers()

    if len(members) > maximum_members:
        raise SystemExit(
            f"{label} contains {len(members)} members, limit {maximum_members}"
        )

    for member in members:
        name = normalise_member(member.name, label)

        if not name:
            continue

        if name in inventory:
            raise SystemExit(
                f"{label} contains duplicate normalised member: {name}"
            )

        if member.ischr() or member.isblk() or member.isfifo():
            raise SystemExit(
                f"{label} contains a device or FIFO member: {member.name}"
            )

        if member.isfile():
            regular_bytes += member.size

            if regular_bytes > maximum_regular_bytes:
                raise SystemExit(
                    f"{label} regular-file size exceeds "
                    f"{maximum_regular_bytes} bytes"
                )

        if member.issym() or member.islnk():
            if not allow_links:
                raise SystemExit(
                    f"{label} contains a link member: {member.name}"
                )

            validate_link_target(
                name,
                member.linkname,
                label,
                member.islnk(),
            )
        elif not allow_links and not (member.isfile() or member.isdir()):
            raise SystemExit(f"{label} contains an unsupported member: {member.name}")

        inventory[name] = member

    return inventory


def read_member(
    handle: tarfile.TarFile,
    member: tarfile.TarInfo,
    label: str,
    maximum: int,
) -> bytes:
    if not member.isfile():
        raise SystemExit(f"{label} is not a regular file")

    if member.size < 0 or member.size > maximum:
        raise SystemExit(
            f"{label} size {member.size} exceeds the limit {maximum}"
        )

    extracted = handle.extractfile(member)

    if extracted is None:
        raise SystemExit(f"{label} could not be read")

    data = extracted.read(maximum + 1)

    if len(data) > maximum:
        raise SystemExit(f"{label} exceeds the read limit")

    return data


def member_sha256(
    handle: tarfile.TarFile,
    member: tarfile.TarInfo,
    label: str,
) -> str:
    if not member.isfile():
        raise SystemExit(f"{label} is not a regular file")

    extracted = handle.extractfile(member)

    if extracted is None:
        raise SystemExit(f"{label} could not be read")

    with extracted:
        return stream_sha256(extracted)


def parse_root_payload_manifest(
    data: bytes,
) -> dict[str, tuple[int, str]]:
    if not data.endswith(b"\n"):
        raise SystemExit("root payload manifest is not newline terminated")

    try:
        text = data.decode("ascii")
    except UnicodeDecodeError as error:
        raise SystemExit(
            f"root payload manifest is not strict ASCII: {error}"
        ) from error

    lines = text[:-1].split("\n")

    if lines[0] != ROOT_PAYLOAD_HEADER:
        raise SystemExit("root payload manifest header is invalid")

    records: dict[str, tuple[int, str]] = {}
    previous = ""

    for number, line in enumerate(lines[1:], start=2):
        match = re.fullmatch(
            r"file (0[0-7]{3}) ([0-9a-f]{64}) ([A-Za-z0-9._/-]+)",
            line,
        )

        if not match:
            raise SystemExit(
                f"root payload manifest record {number} is malformed"
            )

        mode_text, digest, path = match.groups()
        normalised = normalise_member(path, "root payload manifest")

        if normalised != path or path.endswith("/"):
            raise SystemExit(
                f"root payload manifest path is not canonical: {path!r}"
            )

        if path <= previous:
            raise SystemExit(
                "root payload manifest paths are not strictly sorted and unique"
            )
        previous = path

        mode = int(mode_text, 8)
        if mode & 0o022:
            raise SystemExit(
                f"root payload manifest permits group or other writes: {path}"
            )

        if not path.startswith("target/"):
            expected_mode = ROOT_PAYLOAD_OUTER_MODES.get(path)
            if expected_mode is None:
                raise SystemExit(
                    f"root payload manifest contains an unexpected path: {path}"
                )
            if mode != expected_mode:
                raise SystemExit(
                    f"root payload manifest mode for {path} is "
                    f"{mode:04o}, expected {expected_mode:04o}"
                )

        records[path] = (mode, digest)

    missing_required = sorted(ROOT_PAYLOAD_REQUIRED - records.keys())
    if missing_required:
        raise SystemExit(
            "root payload manifest is missing required records: "
            + ", ".join(missing_required)
        )

    return records


def validate_root_payload_manifest(
    outer: tarfile.TarFile,
    outer_inventory: dict[str, tarfile.TarInfo],
    inner: tarfile.TarFile,
    inner_inventory: dict[str, tarfile.TarInfo],
) -> int:
    manifest_member = outer_inventory.get(ROOT_PAYLOAD_MANIFEST)
    if manifest_member is None:
        raise SystemExit("SPK is missing conf/root-payload.manifest")

    records = parse_root_payload_manifest(
        read_member(
            outer,
            manifest_member,
            ROOT_PAYLOAD_MANIFEST,
            16 * 1024 * 1024,
        )
    )

    covered_outer = {
        name
        for name, member in outer_inventory.items()
        if member.isfile()
        and (
            name.startswith("scripts/")
            or (
                name.startswith("conf/")
                and name
                not in {
                    "conf/privilege",
                    "conf/resource",
                    ROOT_PAYLOAD_MANIFEST,
                }
            )
        )
    }
    manifested_outer = {
        path for path in records if not path.startswith("target/")
    }

    if covered_outer != manifested_outer:
        missing = sorted(manifested_outer - covered_outer)
        extra = sorted(covered_outer - manifested_outer)
        raise SystemExit(
            "root payload outer coverage differs"
            f"; missing files={missing}; unmanifested files={extra}"
        )

    covered_target = {
        f"target/{name}"
        for name, member in inner_inventory.items()
        if member.isfile()
    }
    manifested_target = {
        path for path in records if path.startswith("target/")
    }

    if covered_target != manifested_target:
        missing = sorted(manifested_target - covered_target)
        extra = sorted(covered_target - manifested_target)
        raise SystemExit(
            "root payload target coverage differs"
            f"; missing files={missing}; unmanifested files={extra}"
        )

    for path in sorted(records):
        mode, expected_digest = records[path]

        if path.startswith("target/"):
            member = inner_inventory[path.removeprefix("target/")]
            observed_mode = member.mode & 0o7777
            observed_digest = member_sha256(inner, member, path)
        else:
            member = outer_inventory[path]
            # DSM installs these lifecycle scripts with executable modes.
            # Their outer archive representation uses mode 0644.
            if path in {
                "scripts/start-stop-status",
                "scripts/preupgrade",
                "scripts/postupgrade",
            } and member.mode == 0o644:
                observed_mode = 0o755
            else:
                observed_mode = member.mode & 0o7777
            observed_digest = member_sha256(outer, member, path)

        if observed_mode != mode:
            raise SystemExit(
                f"root payload mode mismatch for {path}: "
                f"manifest {mode:04o}, payload {observed_mode:04o}"
            )

        if observed_digest != expected_digest:
            raise SystemExit(
                f"root payload SHA-256 mismatch for {path}"
            )

    active_privilege = outer_inventory.get("conf/privilege")
    if active_privilege is None or member_sha256(
        outer, active_privilege, "conf/privilege"
    ) != records["conf/privilege.bootstrap-package"][1]:
        raise SystemExit("conf/privilege does not match the package-safe privilege template")

    return len(records)


def parse_info(data: bytes) -> dict[str, str]:
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as error:
        raise SystemExit(f"INFO is not valid UTF-8: {error}") from error

    values: dict[str, str] = {}

    for number, raw_line in enumerate(text.splitlines(), start=1):
        line = raw_line.strip()

        if not line or line.startswith("#"):
            continue

        match = re.fullmatch(
            r"([A-Za-z_][A-Za-z0-9_]*)=(.*)",
            line,
        )

        if not match:
            continue

        key = match.group(1)
        raw_value = match.group(2).strip()

        if "$(" in raw_value or "`" in raw_value or "${" in raw_value:
            if key in required_info_fields:
                raise SystemExit(
                    f"INFO field {key} uses dynamic shell expansion"
                )
            continue

        lexer = shlex.shlex(raw_value, posix=True)
        lexer.whitespace_split = True
        lexer.commenters = ""

        try:
            tokens = list(lexer)
        except ValueError as error:
            raise SystemExit(
                f"INFO field {key} has invalid quoting on line {number}: {error}"
            ) from error

        if len(tokens) != 1:
            if key in required_info_fields:
                raise SystemExit(
                    f"INFO field {key} is not one static value"
                )
            continue

        if key in values:
            raise SystemExit(f"INFO contains duplicate field {key}")

        values[key] = tokens[0]

    return values


with spk_path.open("rb") as spk_file, open_verified_spk(spk_file) as outer:
    outer_inventory = inventory_archive(
        outer,
        "SPK archive",
        allow_links=False,
        maximum_members=10_000,
        maximum_regular_bytes=4 * 1024 * 1024 * 1024,
    )

    hardened_payload = hardened_release or ROOT_PAYLOAD_MANIFEST in outer_inventory
    archive_required_members = set(required_members)
    if hardened_payload:
        archive_required_members.add(ROOT_PAYLOAD_MANIFEST)

    missing = sorted(
        member
        for member in archive_required_members
        if member not in outer_inventory
    )

    if missing:
        raise SystemExit(
            "SPK is missing required members: " + ", ".join(missing)
        )

    info = parse_info(
        read_member(
            outer,
            outer_inventory["INFO"],
            "INFO",
            2 * 1024 * 1024,
        )
    )

    missing_info = sorted(
        field
        for field in required_info_fields
        if field not in info
    )

    if missing_info:
        raise SystemExit(
            "INFO is missing required fields: " + ", ".join(missing_info)
        )

    for field, expected in expected_info.items():
        observed = info[field]

        if field == "arch":
            observed_arches = observed.split()

            if expected not in observed_arches:
                raise SystemExit(
                    f"INFO arch {observed!r} does not include {expected!r}"
                )
        elif observed != expected:
            raise SystemExit(
                f"INFO {field} is {observed!r}, expected {expected!r}"
            )

    lifecycle_members = sorted(
        (
            name,
            member,
        )
        for name, member in outer_inventory.items()
        if name.startswith("scripts/") and member.isfile()
    )

    if not lifecycle_members:
        raise SystemExit("SPK contains no lifecycle scripts")

    with tempfile.TemporaryDirectory(
        prefix="tailscale-spk-scripts-"
    ) as temporary_scripts:
        script_root = Path(temporary_scripts)

        for index, (name, member) in enumerate(lifecycle_members):
            data = read_member(
                outer,
                member,
                name,
                4 * 1024 * 1024,
            )
            target = script_root / f"{index:03d}-{PurePosixPath(name).name}"
            target.write_bytes(data)

            result = subprocess.run(
                ["bash", "-n", str(target)],
                check=False,
                capture_output=True,
                text=True,
            )

            if result.returncode != 0:
                detail = (result.stderr or result.stdout).strip()
                raise SystemExit(
                    f"lifecycle shell syntax failed for {name}: {detail}"
                )

    json_members = sorted(
        (
            name,
            member,
        )
        for name, member in outer_inventory.items()
        if name.startswith("conf/")
        and member.isfile()
        and PurePosixPath(name).name in {"privilege", "resource"}
    )

    for name, member in json_members:
        data = read_member(
            outer,
            member,
            name,
            4 * 1024 * 1024,
        )

        try:
            json.loads(data.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as error:
            raise SystemExit(
                f"configuration JSON is invalid for {name}: {error}"
            ) from error

    package_member = outer_inventory["package.tgz"]

    if not package_member.isfile():
        raise SystemExit("package.tgz is not a regular file")

    if package_member.size > 2 * 1024 * 1024 * 1024:
        raise SystemExit("package.tgz exceeds the 2 GiB inspection limit")

    with tempfile.NamedTemporaryFile(
        prefix="tailscale-package-",
        suffix=".tgz",
    ) as package_file:
        extracted = outer.extractfile(package_member)

        if extracted is None:
            raise SystemExit("package.tgz could not be read")

        shutil.copyfileobj(extracted, package_file)
        package_file.flush()

        try:
            with tarfile.open(package_file.name, mode="r:*") as inner:
                inner_inventory = inventory_archive(
                    inner,
                    "package.tgz",
                    allow_links=not hardened_payload,
                    maximum_members=100_000,
                    maximum_regular_bytes=16 * 1024 * 1024 * 1024,
                )

                if hardened_payload:
                    root_payload_records = validate_root_payload_manifest(
                        outer,
                        outer_inventory,
                        inner,
                        inner_inventory,
                    )
        except tarfile.TarError as error:
            raise SystemExit(
                f"package.tgz is not a readable archive: {error}"
            ) from error

        if not any(member.isfile() for member in inner_inventory.values()):
            raise SystemExit("package.tgz contains no regular payload file")

print(f"PASS: INFO package matches {expected_info['package']!r}.")
print(f"PASS: INFO version matches {expected_info['version']!r}.")
print(f"PASS: SPK basename and SHA-256 match {artifact_role!r}.")
print(f"PASS: INFO architecture includes {expected_info['arch']!r}.")
print(f"PASS: INFO minimum DSM matches {expected_info['os_min_ver']!r}.")
print(f"PASS: validated {len(outer_inventory)} outer SPK members.")
print(f"PASS: validated {len(inner_inventory)} package.tgz members.")
if hardened_payload:
    print(f"PASS: validated {root_payload_records} root payload records.")
print(f"PASS: validated {len(lifecycle_members)} lifecycle shell scripts.")
print(f"PASS: validated {len(json_members)} package configuration files.")
PY

INSPECTION_RC=$?
printf 'SPK inspection status: %s\n' "$INSPECTION_RC"

if [ "$INSPECTION_RC" -ne 0 ]; then
  echo "STOP: static SPK inspection failed."
  exit "$INSPECTION_RC"
fi

release_pass "static SPK inspection completed without executing package content."
release_notice "no package was installed, started, published or transferred to DSM."
