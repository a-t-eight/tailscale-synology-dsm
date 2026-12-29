#!/usr/bin/env bash
set -u

export PATH="/usr/syno/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export LC_ALL=C

PACKAGE="iptables-netfilter-extensions"
VERSION="1.1.0-4"
OS_MIN_VER="7.3-86009"
PLATFORM="geminilake"
KERNEL="4.4.302+"
PACKAGE_PARENT="/var/packages"
PACKAGE_ROOT="${PACKAGE_PARENT}/${PACKAGE}"
PACKAGE_TARGET="${PACKAGE_ROOT}/target"
ROOT_BASE="/usr/local/libexec/${PACKAGE}"
ROOT_CURRENT="${ROOT_BASE}/current"
ROOT_PAYLOAD="${ROOT_BASE}/versions/${VERSION}"
ROOT_CONTROLLER="/usr/local/sbin/iptables-netfilter-rootctl"
STATE_DIR="/usr/local/var/${PACKAGE}"
STATE_FILE="${STATE_DIR}/integration.state"
ACTIVE_MARKER="${STATE_DIR}/active"
MODULE_MARKER="${STATE_DIR}/module.loaded"
BOOT_ID_FILE="/proc/sys/kernel/random/boot_id"
UNIT_DIR="/etc/systemd/system"
COMPANION_UNIT="${PACKAGE}.service"
COMPANION_UNIT_FILE="${UNIT_DIR}/${COMPANION_UNIT}"
EXTENSION_DIR="/lib/iptables"
EXTENSIONS=(libxt_mark.so libxt_connmark.so libxt_CONNMARK.so)
# Reviewed v1.1.0-4 Geminilake SPK built from 7decdf4e550b9cf448b8fc28e37ae844b8963c60.
# Outer SPK SHA-256: 73e53edc36ebd30af803c34d985df8c3501c8b227b8bb4033ee2cd245b0641f9
INFO_CHECKSUM="e2467a50756a18c3e35c24c17034aa3d"
CONTROLLER_SHA256="3f6e0eeeec67325a99ac0529a61cdc633d4d12f18e2a4c16b16ef2062d3ffc84"
SOURCE_MANIFEST_SHA256="59c1c076ab88df15a0479e0332796dee0fd50546c1ccc8aa1f49c381a555f19c"
ROOT_MANIFEST_SHA256="430bbe06e9d2532c7332b83d3c2984f4882415ab588f3f3575ef11e731ee5496"
MODULE_SHA256="77842814e2d0ea77df6f87506e480256898b97234e937c725913d07bf343dfe1"

usage() {
  printf '%s\n' \
    "Usage: sudo /bin/bash $0" \
    "Check the pinned DSM 7.4.1-90080 companion and its privileged integration." \
    "Exit 0 means static readiness. Exit 1 means readiness could not be established."
}

stop() {
  printf '%s: %s\n' "$1" "$2" >&2
  exit 1
}

exists() {
  [[ -e "$1" || -L "$1" ]]
}

# An inaccessible ancestor can make an existing entry appear absent.
confirmed_absent() {
  local entry="$1"
  local parent="${entry%/*}"

  ! exists "$entry" || return 1

  while [[ -n "$parent" ]] && ! exists "$parent"; do
    parent="${parent%/*}"
  done

  [[ -d "${parent:-/}" && -r "${parent:-/}" && -x "${parent:-/}" ]]
}

setting() {
  awk -v key="$1" '
    index($0, key "=") == 1 { value = substr($0, length(key) + 2); count++ }
    END {
      if (count != 1) {
        exit 1
      }
      print value
    }
  '
}

trusted_root_entry() {
  local metadata mode

  metadata="$(stat -c '%u:%g:%a' -- "$1")" || return 1
  [[ "$metadata" =~ ^0:0:([0-7]{3,4})$ ]] || return 1
  mode="${BASH_REMATCH[1]}"
  (((8#$mode & 8#022) == 0))
}

require_root_directory() {
  local entry="$1"

  if [[ ! -d "$entry" || -L "$entry" || ! -r "$entry" || ! -x "$entry" ]] ||
    ! trusted_root_entry "$entry"; then
    stop PARTIAL "missing or untrusted directory: $entry"
  fi
}

require_root_file() {
  local entry="$1"
  local mode="$2"

  [[ -f "$entry" && ! -L "$entry" && -r "$entry" ]] &&
    [[ "$(stat -c '%u:%g:%a:%h' -- "$entry")" == "0:0:$mode:1" ]] ||
    stop PARTIAL "missing or untrusted file: $entry (expected root:root, mode $mode, one link)"
}

require_link() {
  local entry="$1"
  local target="$2"

  [[ -L "$entry" && -e "$entry" ]] &&
    [[ "$(stat -c '%u:%g' -- "$entry")" == "0:0" ]] &&
    [[ "$(readlink -- "$entry")" == "$target" ]] ||
    stop PARTIAL "missing, dangling or unexpected link: $entry (expected $target)"
}

require_sha256() {
  local entry="$1"
  local expected="$2"
  local digest

  [[ -f "$entry" && ! -L "$entry" && -r "$entry" ]] &&
    digest="$(sha256sum -- "$entry")" &&
    [[ "${digest%% *}" == "$expected" ]] ||
    stop PARTIAL "missing or mismatched pinned content: $entry"
}

contains_word() {
  [[ " $1 " == *" $2 "* ]]
}

# BEGIN TAILSCALE_PROCFS_GUARD
tailscale_process_scan() (
  # Exit 0 for stopped, 1 for a matching process, and 2 for an unreliable scan.
  scan_status=0
  printf 'procfs-first\000procfs-second\000' |
    LC_ALL=C awk -v proc_root=/proc -v shell_pid="$$" '
      function present(directory) {
        return system("test ! -d \"" directory "\"") != 0
      }

      BEGIN {
        RS = "\000"
        probe_file = "/dev/stdin"
        if ((getline probe < probe_file) != 1 || probe != "procfs-first" ||
            (getline probe < probe_file) != 1 || probe != "procfs-second" ||
            (getline probe < probe_file) != 0) exit 2
        close(probe_file)

        prefix = proc_root "/"
        for (entry = 1; entry < ARGC; entry++) {
          directory = ARGV[entry]
          if (index(directory, prefix) != 1) exit 2
          pid = substr(directory, length(prefix) + 1)
          if (pid !~ /^[1-9][0-9]*$/) continue
          required = (pid == "1" || pid == shell_pid)

          # Use NUL framing here as well so a newline inside comm cannot
          # turn a longer name into an exact match.
          comm_file = directory "/comm"
          result = getline comm < comm_file
          close(comm_file)
          if (result != 1 || comm !~ /\n$/) {
            if (required || present(directory)) uncertain = 1
            continue
          }
          if (comm == "tailscaled\n") busy = 1

          args_file = directory "/cmdline"
          first_result = getline first < args_file
          second_result = 0
          if (first_result == 1 && first == "/bin/bash") {
            second_result = getline second < args_file
          }
          close(args_file)
          if (first_result < 0 || second_result < 0 ||
              (required && first_result != 1)) {
            if (required || present(directory)) uncertain = 1
            continue
          }
          if (first_result == 0) continue
          if (pid == "1") saw_init = 1
          if (pid == shell_pid) saw_shell = 1

          if (first == "tailscaled" || first ~ /^\/(.*\/)?tailscaled$/ ||
              (second_result == 1 &&
               second == "/var/packages/Tailscale/scripts/tailscale-netfilter-reconciler")) {
            busy = 1
          }
        }

        if (!saw_init || !saw_shell) exit 2
        if (busy) exit 1
        if (uncertain) exit 2
        exit 0
      }
    ' /proc/[0-9]* 2> /dev/null || scan_status=$?
  case "$scan_status" in
    0 | 1) exit "$scan_status" ;;
    *) exit 2 ;;
  esac
)
# END TAILSCALE_PROCFS_GUARD

payload_records() {
  cat << PAYLOAD
$MODULE_SHA256 lib/modules/geminilake/4.4.302+/net/netfilter/xt_connmark.ko xt_connmark.ko 644 644
0d53af709f3dde02b905a538e0278976a0532cdbc02d6119142878166acb8d46 libexec/$PACKAGE/root-runtime root-runtime 755 755
890c069c06fb7329ee373a32c2b77546cd931b785ba326cefb87bea81b7d2407 share/$PACKAGE/build-info build-info 644 644
907ab3696dd8f06d195db427d674bec574ece84eb6e81423bdf3b78fa77214c0 lib/iptables/libxt_mark.so lib/iptables/libxt_mark.so 755 644
64e69fd38c4ad9c4e23b1ea7905a6eec6cfb4d4f975dcc5e11594835eacfb8f5 lib/iptables/libxt_connmark.so lib/iptables/libxt_connmark.so 755 644
e44dc483882f14d067ff27226745885b2bfcf3f4f620a9419cf5ce49c3224c38 lib/iptables/libxt_CONNMARK.so lib/iptables/libxt_CONNMARK.so 755 644
80f6ead0c67131b2819542a4f32c2229bec856b745680f8e668ca87e934b5b10 share/$PACKAGE/systemd/$PACKAGE.service.in systemd/$PACKAGE.service.in 644 644
935da08f6fc4652b9e2be61abc9c36ddacfc3abc48e8bf16cbdcc91a30a5140d share/$PACKAGE/systemd/tailscale-package-dropin.conf.in systemd/tailscale-package-dropin.conf.in 644 644
PAYLOAD
}

check_installed_package() {
  local digest installed installed_mode count=0

  require_root_directory "$PACKAGE_PARENT"
  require_root_directory "$PACKAGE_ROOT"
  require_root_directory "${PACKAGE_ROOT}/conf"
  if [[ ! -f "$INFO" || -L "$INFO" ||
    "$(stat -c '%h' -- "$INFO")" != "1" ]] || ! trusted_root_entry "$INFO"; then
    stop PARTIAL "installed package INFO is untrusted"
  fi

  require_root_file "${PACKAGE_ROOT}/conf/iptables-netfilter-rootctl" 644
  require_sha256 "${PACKAGE_ROOT}/conf/iptables-netfilter-rootctl" "$CONTROLLER_SHA256"
  require_root_file "${PACKAGE_ROOT}/conf/PAYLOAD.SHA256" 644
  require_sha256 "${PACKAGE_ROOT}/conf/PAYLOAD.SHA256" "$SOURCE_MANIFEST_SHA256"

  while read -r digest installed _ installed_mode _; do
    if [[ ! "$digest" =~ ^[0-9a-f]{64}$ ]]; then
      stop UNKNOWN "approved artifact content pins are unavailable"
    fi
    require_sha256 "${PACKAGE_TARGET}/${installed}" "$digest"
    [[ "$(stat -c '%a:%h' -- "${PACKAGE_TARGET}/${installed}")" == "$installed_mode:1" ]] ||
      stop PARTIAL "unexpected installed mode or link count: ${PACKAGE_TARGET}/${installed}"
    count=$((count + 1))
  done <<< "$PAYLOAD_RECORDS"
  [[ "$count" -eq 8 ]] || stop UNKNOWN "expected exactly eight installed payload records"
}

check_no_pending_operations() {
  local blocker

  for blocker in "${STATE_DIR}/runtime.lock" "${STATE_DIR}/apply.transaction"; do
    if exists "$blocker"; then
      stop PARTIAL "companion operation or incomplete recovery entry: $blocker"
    fi
    confirmed_absent "$blocker" ||
      stop UNKNOWN "cannot establish whether $blocker exists"
  done
}

if [[ "$#" -eq 1 && "$1" == "--help" ]]; then
  usage
  exit 0
fi

if [[ "$#" -ne 0 ]]; then
  usage >&2
  exit 2
fi

if confirmed_absent "$PACKAGE_ROOT"; then
  stop ABSENT "$PACKAGE package directory is missing"
fi

INFO="${PACKAGE_ROOT}/INFO"
if [[ ! -d "$PACKAGE_ROOT" || ! -f "$INFO" || ! -r "$INFO" ]]; then
  stop UNKNOWN "cannot inspect installed package metadata: $INFO"
fi

if [[ "$(setting package < "$INFO")" != "\"${PACKAGE}\"" ||
"$(setting version < "$INFO")" != "\"${VERSION}\"" ||
"$(setting arch < "$INFO")" != "\"${PLATFORM}\"" ||
"$(setting os_min_ver < "$INFO")" != "\"${OS_MIN_VER}\"" ]]; then
  stop PARTIAL "installed metadata does not identify the reviewed $PACKAGE $VERSION package for $PLATFORM"
fi

if [[ ! "$INFO_CHECKSUM" =~ ^[0-9a-f]{32}$ ||
  ! "$CONTROLLER_SHA256" =~ ^[0-9a-f]{64}$ ||
  ! "$SOURCE_MANIFEST_SHA256" =~ ^[0-9a-f]{64}$ ||
  ! "$ROOT_MANIFEST_SHA256" =~ ^[0-9a-f]{64}$ ||
  ! "$MODULE_SHA256" =~ ^[0-9a-f]{64}$ ]]; then
  stop UNKNOWN "approved artifact pins are unavailable"
fi

[[ "$(setting checksum < "$INFO")" == "\"${INFO_CHECKSUM}\"" ]] ||
  stop PARTIAL "installed metadata does not identify the reviewed artifact checksum"

PAYLOAD_RECORDS="$(payload_records)" || stop UNKNOWN "cannot read the approved payload records"
check_installed_package

check_no_pending_operations

INTEGRATION_FOUND=0
for ARTIFACT in \
  "$ROOT_BASE" "$STATE_DIR" "$ROOT_CONTROLLER" "$COMPANION_UNIT_FILE" \
  "${UNIT_DIR}/pkgctl-Tailscale.service.d/20-${PACKAGE}.conf" \
  "${UNIT_DIR}/pkgctl-tailscale.service.d/20-${PACKAGE}.conf" \
  "/sys/module/xt_connmark" "${EXTENSIONS[@]/#/${EXTENSION_DIR}/}"; do
  if exists "$ARTIFACT"; then
    INTEGRATION_FOUND=1
    break
  fi
  confirmed_absent "$ARTIFACT" ||
    stop UNKNOWN "cannot establish whether $ARTIFACT exists"
done

if [[ "$INTEGRATION_FOUND" -eq 0 ]]; then
  stop "INSTALLED ONLY" "$PACKAGE $VERSION package bytes match the reviewed artifact. Privileged integration evidence is absent."
fi

[[ "$(id -u)" == "0" ]] ||
  stop UNKNOWN "administrator privileges are required to verify the privileged integration"

DSM_VERSION="/etc.defaults/VERSION"
[[ -r "$DSM_VERSION" && "$(setting productversion < "$DSM_VERSION")" == '"7.4.1"' &&
"$(setting buildnumber < "$DSM_VERSION")" == '"90080"' &&
"$(uname -r)" == "$KERNEL" && "$(uname -m)" == "x86_64" ]] ||
  stop PARTIAL "expected DSM 7.4.1-90080 on x86_64 with kernel $KERNEL"

if [[ -r /proc/syno_platform ]]; then
  PLATFORM_NAME="$(tr '[:upper:]' '[:lower:]' < /proc/syno_platform)" ||
    stop UNKNOWN "cannot read /proc/syno_platform"
else
  PLATFORM_NAME="$(uname -a | sed -n 's/.*[[:space:]]synology_\([^_]*\)_.*/\1/p')" ||
    stop UNKNOWN "cannot determine the Synology platform"
fi
[[ "$PLATFORM_NAME" == "$PLATFORM" ]] ||
  stop PARTIAL "expected Synology platform $PLATFORM"

for DIRECTORY in \
  "/usr/local" "${STATE_DIR%/*}" "$STATE_DIR" "${ROOT_BASE%/*}" "$ROOT_BASE" \
  "${ROOT_BASE}/versions" "$ROOT_PAYLOAD" "${ROOT_PAYLOAD}/lib" "${ROOT_PAYLOAD}/lib/iptables" \
  "${ROOT_PAYLOAD}/systemd" "/usr/local/sbin" "/etc/systemd" "$UNIT_DIR" "/usr/lib" "/usr/lib/iptables"; do
  require_root_directory "$DIRECTORY"
done

require_root_file "$ACTIVE_MARKER" 644
cmp -s -- "$ACTIVE_MARKER" <(printf '%s\n' "$VERSION") ||
  stop PARTIAL "the active integration marker does not identify version $VERSION"

require_root_file "$STATE_FILE" 600
TAILSCALE_UNIT="$(setting TAILSCALE_UNIT < "$STATE_FILE")" ||
  stop PARTIAL "cannot determine the Tailscale unit from integration state"
case "$TAILSCALE_UNIT" in
  pkgctl-Tailscale.service | pkgctl-tailscale.service) ;;
  *) stop PARTIAL "integration state names an unexpected Tailscale unit" ;;
esac

cmp -s -- "$STATE_FILE" <(printf '%s\n' \
  "PACKAGE_VERSION=$VERSION" \
  "TAILSCALE_UNIT=$TAILSCALE_UNIT" \
  "MODULE_SHA256=$MODULE_SHA256" \
  "PLATFORM=$PLATFORM" \
  "KERNEL_RELEASE=$KERNEL" \
  "SOURCE_TCVERSION=7.3" \
  "ROOT_MANIFEST_SHA256=$ROOT_MANIFEST_SHA256") ||
  stop PARTIAL "integration state does not match the pinned package, module and root manifest"

require_link "$ROOT_CURRENT" "$ROOT_PAYLOAD"
require_root_file "$ROOT_CONTROLLER" 755
require_sha256 "$ROOT_CONTROLLER" "$CONTROLLER_SHA256"
require_root_file "${ROOT_PAYLOAD}/ROOT_PAYLOAD.SHA256" 644
require_sha256 "${ROOT_PAYLOAD}/ROOT_PAYLOAD.SHA256" "$ROOT_MANIFEST_SHA256"

PROMOTED_FILES=()
while read -r DIGEST _ PROMOTED _ PROMOTED_MODE; do
  require_root_file "${ROOT_PAYLOAD}/${PROMOTED}" "$PROMOTED_MODE"
  require_sha256 "${ROOT_PAYLOAD}/${PROMOTED}" "$DIGEST"
  PROMOTED_FILES+=("./$PROMOTED")
done <<< "$PAYLOAD_RECORDS"
[[ "${#PROMOTED_FILES[@]}" -eq 8 ]] || stop UNKNOWN "expected exactly eight promoted payload records"

ROOT_INVENTORY="$(cd -- "$ROOT_PAYLOAD" && find . -mindepth 1 -print)" ||
  stop UNKNOWN "cannot inspect the promoted root inventory"
EXPECTED_INVENTORY="$(printf '%s\n' './ROOT_PAYLOAD.SHA256' './lib' './lib/iptables' './systemd' "${PROMOTED_FILES[@]}")" ||
  stop UNKNOWN "cannot assemble the expected promoted root inventory"
SORTED_ROOT_INVENTORY="$(sort <<< "$ROOT_INVENTORY")" ||
  stop UNKNOWN "cannot sort the observed promoted root inventory"
SORTED_EXPECTED_INVENTORY="$(sort <<< "$EXPECTED_INVENTORY")" ||
  stop UNKNOWN "cannot sort the expected promoted root inventory"
[[ "$SORTED_ROOT_INVENTORY" == "$SORTED_EXPECTED_INVENTORY" ]] ||
  stop PARTIAL "promoted root inventory contains missing or unexpected paths"

[[ "$(readlink -f -- "$EXTENSION_DIR")" == "/usr/lib/iptables" ]] ||
  stop PARTIAL "the DSM Xtables extension directory resolves to an unexpected location"

for EXTENSION in "${EXTENSIONS[@]}"; do
  require_link "${EXTENSION_DIR}/${EXTENSION}" "${ROOT_CURRENT}/lib/iptables/${EXTENSION}"
done

require_root_file "$MODULE_MARKER" 600
if ! BOOT_ID="$(cat -- "$BOOT_ID_FILE")" ||
  [[ ! "$BOOT_ID" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; then
  stop UNKNOWN "cannot determine the current kernel boot ID"
fi
cmp -s -- "$MODULE_MARKER" <(printf '%s %s\n' "$BOOT_ID" "$MODULE_SHA256") ||
  stop PARTIAL "xt_connmark ownership marker does not match the current boot and pinned module"

[[ -r /sys/module/xt_connmark/initstate &&
  "$(cat /sys/module/xt_connmark/initstate)" == "live" ]] ||
  stop PARTIAL "xt_connmark is not confirmed loaded and live"

# Match the r3 service search order. Inspect the selected provider, without invoking it.
if ! IPTABLES="$(PATH="/var/packages/Tailscale/target/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
  command -v iptables)" ||
  [[ "$IPTABLES" != "/usr/sbin/iptables" || ! -L "$IPTABLES" ||
    "$(stat -c '%u:%g' -- "$IPTABLES")" != "0:0" ||
    "$(readlink -f -- "$IPTABLES")" != "/usr/bin/iptables" ||
    ! -f /usr/bin/iptables || ! -x /usr/bin/iptables ]] ||
  ! trusted_root_entry /usr/bin/iptables; then
  stop PARTIAL "the r3 service path does not resolve to the expected trusted DSM iptables provider"
fi

if ! XTABLES_LIBRARY="$(readlink -f -- /lib/libxtables.so.12)" ||
  [[ "$XTABLES_LIBRARY" != "/usr/lib/libxtables.so.12.2.0" ||
    ! -f "$XTABLES_LIBRARY" || ! -r "$XTABLES_LIBRARY" ]] ||
  ! trusted_root_entry "$XTABLES_LIBRARY"; then
  stop PARTIAL "the DSM libxtables.so.12 dependency is missing or untrusted"
fi

DROPIN_DIR="${UNIT_DIR}/${TAILSCALE_UNIT}.d"
DROPIN="${DROPIN_DIR}/20-${PACKAGE}.conf"
require_root_directory "$DROPIN_DIR"
require_root_file "$DROPIN" 644
cmp -s -- "$DROPIN" "${ROOT_PAYLOAD}/systemd/tailscale-package-dropin.conf.in" ||
  stop PARTIAL "the Tailscale dependency drop-in differs from the reviewed template"

require_root_file "$COMPANION_UNIT_FILE" 644
cmp -s -- "$COMPANION_UNIT_FILE" \
  <(sed "s|@TAILSCALE_UNIT@|$TAILSCALE_UNIT|g" "${ROOT_PAYLOAD}/systemd/${PACKAGE}.service.in") ||
  stop PARTIAL "the companion unit differs from the reviewed template"

COMPANION_PROPERTIES="$(systemctl show --all \
  -p LoadState -p ActiveState -p SubState -p Result -p FragmentPath -p DropInPaths -p NeedDaemonReload \
  "$COMPANION_UNIT")" ||
  stop UNKNOWN "cannot inspect the effective companion unit"

COMPANION_DROPINS="$(setting DropInPaths <<< "$COMPANION_PROPERTIES")" &&
  [[ -z "$COMPANION_DROPINS" &&
    "$(setting LoadState <<< "$COMPANION_PROPERTIES")" == loaded &&
    "$(setting ActiveState <<< "$COMPANION_PROPERTIES")" == active &&
    "$(setting SubState <<< "$COMPANION_PROPERTIES")" == exited &&
    "$(setting Result <<< "$COMPANION_PROPERTIES")" == success &&
    "$(setting FragmentPath <<< "$COMPANION_PROPERTIES")" == "$COMPANION_UNIT_FILE" &&
    "$(setting NeedDaemonReload <<< "$COMPANION_PROPERTIES")" == no ]] ||
  stop PARTIAL "the reviewed companion unit is not confirmed active with its loaded configuration"

case "$TAILSCALE_UNIT" in
  pkgctl-Tailscale.service) ALTERNATE_TAILSCALE_UNIT="pkgctl-tailscale.service" ;;
  pkgctl-tailscale.service) ALTERNATE_TAILSCALE_UNIT="pkgctl-Tailscale.service" ;;
esac
ALTERNATE_PROPERTIES="$(systemctl show --all -p LoadState "$ALTERNATE_TAILSCALE_UNIT")" ||
  stop UNKNOWN "cannot inspect the alternate Tailscale unit"
[[ "$(setting LoadState <<< "$ALTERNATE_PROPERTIES")" == not-found ]] ||
  stop PARTIAL "the alternate Tailscale unit is present or ambiguous"

TAILSCALE_PROPERTIES="$(systemctl show --all \
  -p LoadState -p ActiveState -p FragmentPath -p DropInPaths -p Requires -p After -p NeedDaemonReload \
  "$TAILSCALE_UNIT")" ||
  stop UNKNOWN "cannot inspect the effective Tailscale unit"

if ! DROPIN_PATHS="$(setting DropInPaths <<< "$TAILSCALE_PROPERTIES")" ||
  ! REQUIRES="$(setting Requires <<< "$TAILSCALE_PROPERTIES")" ||
  ! AFTER="$(setting After <<< "$TAILSCALE_PROPERTIES")" ||
  [[ "$(setting LoadState <<< "$TAILSCALE_PROPERTIES")" != loaded ||
  "$(setting FragmentPath <<< "$TAILSCALE_PROPERTIES")" != "/usr/local/lib/systemd/system/${TAILSCALE_UNIT}" ||
  "$(setting NeedDaemonReload <<< "$TAILSCALE_PROPERTIES")" != no ||
  "$DROPIN_PATHS" != "$DROPIN" ]] ||
  ! contains_word "$REQUIRES" "$COMPANION_UNIT" ||
  ! contains_word "$AFTER" "$COMPANION_UNIT"; then
  stop PARTIAL "Tailscale is missing the effective reviewed Requires and After dependency"
fi

case "$(setting ActiveState <<< "$TAILSCALE_PROPERTIES")" in
  inactive | failed) ;;
  *) stop PARTIAL "Tailscale is not confirmed stopped" ;;
esac

PROCESS_RESULT=0
tailscale_process_scan || PROCESS_RESULT=$?
case "$PROCESS_RESULT" in
  0) ;;
  1) stop PARTIAL "a Tailscale daemon or reconciler is still running" ;;
  *) stop UNKNOWN "cannot establish whether Tailscale processes are running" ;;
esac

check_no_pending_operations

printf 'READY: static companion checks passed for %s %s on %s (%s).\n' \
  "$PACKAGE" "$VERSION" "$PLATFORM" "$KERNEL"
printf '%s\n' 'Live Xtables loading and rule capability require the separate attended verification.'
