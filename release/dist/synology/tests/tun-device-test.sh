#!/bin/bash

# The generated definitions consume the fixture variables and mocked functions.
# shellcheck disable=SC2034,SC2329

set -euo pipefail

SCRIPT_DIR="$(
    cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &&
        pwd
)"

REPO_ROOT="$(
    cd -- "${SCRIPT_DIR}/../../../.." &&
        pwd
)"

START_STOP_SOURCE="${REPO_ROOT}/release/dist/synology/files/scripts/start-stop-status"

TEST_ROOT="$(mktemp -d)"
DEFINITIONS="${TEST_ROOT}/start-stop-definitions.sh"

PASS_COUNT=0

cleanup() {
    rm -rf -- "${TEST_ROOT}"
}

trap cleanup EXIT

mkdir -p \
    "${TEST_ROOT}/pkgvar" \
    "${TEST_ROOT}/pkgdest/bin"

awk '
    /^case \$1 in/ {
        exit
    }

    {
        print
    }
' "${START_STOP_SOURCE}" >"${DEFINITIONS}"

export SYNOPKG_DSM_VERSION_MAJOR=7
export SYNOPKG_PKGVAR="${TEST_ROOT}/pkgvar"
export SYNOPKG_PKGDEST="${TEST_ROOT}/pkgdest"
export SYNOPKG_PKGNAME=Tailscale

# shellcheck source=/dev/null
source "${DEFINITIONS}"


fail() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}


reset_case() {
    CASE_ROOT="${TEST_ROOT}/$1"

    mkdir -p -- "${CASE_ROOT}/dev"

    TUN_DEVICE="${CASE_ROOT}/dev/net/tun"
    TUN_PROC_MISC="${CASE_ROOT}/proc-misc"
    TUN_WAIT_ATTEMPTS=2
    TUN_WAIT_SECONDS=0
    TUN_DEVICE_NUMBERS=a:c8

    printf '200 tun\n' >"${TUN_PROC_MISC}"
    : >"${CASE_ROOT}/mknod.log"
    : >"${CASE_ROOT}/chmod.log"
}

# Keep real file-type and symlink checks except for the simulated character
# device. No test needs to open or create a kernel device.
function [ {
    if [[ "$1" == -c && "$2" == "${TUN_DEVICE}" ]]; then
        [[ -n "${TUN_DEVICE_NUMBERS}" && -f "${TUN_DEVICE}" ]]
    else
        builtin [ "$@"
    fi
}

stat() {
    if [[ "$*" == "-c %t:%T -- ${TUN_DEVICE}" ]]; then
        printf '%s\n' "${TUN_DEVICE_NUMBERS}"
    else
        command stat "$@"
    fi
}

mknod() {
    printf '%s\n' "$*" >>"${CASE_ROOT}/mknod.log"
    umask >"${CASE_ROOT}/mknod.umask"
    [[ ! -e "${TUN_DEVICE}" && ! -L "${TUN_DEVICE}" ]] || return 1
    touch -- "${TUN_DEVICE}"
}

chmod() {
    printf '%s\n' "$*" >>"${CASE_ROOT}/chmod.log"
    return 1
}

try_load_tun_driver() {
    return 1
}

run_tun_attempt() {
    (
        umask 077
        ensure_tun_created
    ) >"${CASE_ROOT}/output.log" 2>&1
}

expect_no_node_changes() {
    [ ! -s "${CASE_ROOT}/mknod.log" ] || fail "existing path triggered mknod"
    [ ! -s "${CASE_ROOT}/chmod.log" ] || fail "existing path triggered chmod"
}

expect_rejection() {
    if run_tun_attempt; then
        fail "unsafe path was accepted: ${TUN_DEVICE}"
    fi

    grep -Fq -- "$1" "${CASE_ROOT}/output.log" ||
        fail "expected diagnostic not reported: $1"

    expect_no_node_changes
}

pass_case() {
    printf 'PASS\n'
    PASS_COUNT=$((PASS_COUNT + 1))
}

printf 'TEST: existing TUN device is accepted and left alone ... '
reset_case existing
mkdir -m 0700 -- "${TUN_DEVICE%/*}"
printf 'existing device\n' >"${TUN_DEVICE}"

run_tun_attempt || fail "existing TUN device was rejected"
expect_no_node_changes
grep -Fxq 'existing device' "${TUN_DEVICE}" || fail "existing TUN device changed"
pass_case

printf 'TEST: missing TUN node is created with major 10 minor 200 ... '
reset_case create

run_tun_attempt || fail "missing TUN device was not created"

grep -Fxq -- "${TUN_DEVICE} c 10 200" "${CASE_ROOT}/mknod.log" ||
    fail "mknod did not receive character-device major/minor 10:200"
grep -Fxq '0000' "${CASE_ROOT}/mknod.umask" ||
    fail "mknod did not create the node with mode 0666"
[ "$(stat -c %a -- "${TUN_DEVICE%/*}")" = 755 ] ||
    fail "new device directory is not mode 0755"
[ ! -s "${CASE_ROOT}/chmod.log" ] || fail "node creation triggered chmod"
grep -Fq -- "kernel TUN device is ready at ${TUN_DEVICE}" "${CASE_ROOT}/output.log" ||
    fail "successful TUN creation was not logged"
pass_case

printf 'TEST: existing TUN directory mode is preserved during creation ... '
reset_case existing-directory
mkdir -m 0700 -- "${TUN_DEVICE%/*}"

run_tun_attempt || fail "TUN device was not created in existing directory"
[ "$(stat -c %a -- "${TUN_DEVICE%/*}")" = 700 ] ||
    fail "existing directory permissions changed"
[ ! -s "${CASE_ROOT}/chmod.log" ] || fail "directory triggered chmod"
pass_case

printf 'TEST: regular files and wrong character devices are refused ... '
for entry in regular wrong-device; do
    reset_case "${entry}"
    if [ "${entry}" = regular ]; then
        TUN_DEVICE_NUMBERS=""
    else
        TUN_DEVICE_NUMBERS=1:3
    fi
    mkdir -- "${TUN_DEVICE%/*}"
    printf 'original path\n' >"${TUN_DEVICE}"

    expect_rejection "unexpected TUN device path"
    grep -Fxq 'original path' "${TUN_DEVICE}" || fail "existing path changed"
done
pass_case

printf 'TEST: symlinks are refused even when the target looks valid ... '
for entry in valid-target missing-target; do
    reset_case "${entry}"
    mkdir -- "${TUN_DEVICE%/*}"
    target="${CASE_ROOT}/target"
    if [ "${entry}" = valid-target ]; then
        printf 'original target\n' >"${target}"
    fi
    ln -s -- "${target}" "${TUN_DEVICE}"

    expect_rejection "unexpected TUN device path"
    [ "$(readlink -- "${TUN_DEVICE}")" = "${target}" ] || fail "existing symlink changed"
    if [ "${entry}" = valid-target ]; then
        grep -Fxq 'original target' "${target}" || fail "symlink target changed"
    fi
done
pass_case

printf 'TEST: symlink parents are refused before directory creation ... '
for entry in symlink-parent symlink-ancestor; do
    reset_case "${entry}"
    target="${CASE_ROOT}/target"
    mkdir -m 0700 -- "${target}"
    if [ "${entry}" = symlink-parent ]; then
        ln -s -- "${target}" "${TUN_DEVICE%/*}"
    else
        ln -s -- "${target}" "${CASE_ROOT}/dev/linked"
        TUN_DEVICE="${CASE_ROOT}/dev/linked/net/tun"
    fi

    expect_rejection "unsafe TUN device directory path"
    [ "$(stat -c %a -- "${target}")" = 700 ] || fail "symlink target mode changed"
    [ -z "$(ls -A -- "${target}")" ] || fail "symlink target contents changed"
done
pass_case

printf 'TEST: unavailable TUN driver fails clearly ... '
reset_case unavailable
printf '42 other\n' >"${TUN_PROC_MISC}"

expect_rejection "kernel TUN driver is unavailable"
pass_case

printf '\nResults: %d passed, 0 failed\n' "${PASS_COUNT}"
