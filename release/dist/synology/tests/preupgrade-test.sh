#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
FILES="${SCRIPT_DIR}/../files"
TEST_ROOT="$(mktemp -d /tmp/tailscale-preupgrade.XXXXXXXX)"

PACKAGE_ROOT="${TEST_ROOT}/var/packages/Tailscale"
CONF="${PACKAGE_ROOT}/conf"
CONTROL="${CONF}/root-control"
PACKAGE_VAR="${TEST_ROOT}/appdata"
HOOK="${TEST_ROOT}/preupgrade"
DSM_LOG="${TEST_ROOT}/dsm-log"

cleanup() {
    if [ -d "${CONTROL}" ] && [ ! -L "${CONTROL}" ]; then
        chmod u+rwx "${CONTROL}"
        if [ -d "${CONTROL}/transactions" ] && [ ! -L "${CONTROL}/transactions" ]; then
            chmod u+rwx "${CONTROL}/transactions"
        fi
    fi
    rm -rf -- "${TEST_ROOT}"
}
trap cleanup EXIT

# Give the fixture copy a synthetic package root and ownership identity.
# The production hook uses fixed values for both.
sed -e "s|^package_root=/var/packages/Tailscale$|package_root=${PACKAGE_ROOT}|" \
    -e "s|^root_uid=0$|root_uid=$(id -u)|" \
    "${FILES}/scripts/preupgrade" >"${HOOK}"
if ! grep -Fxq "package_root=${PACKAGE_ROOT}" "${HOOK}" ||
    ! grep -Fxq "root_uid=$(id -u)" "${HOOK}" ||
    grep -Fxq 'package_root=/var/packages/Tailscale' "${HOOK}"; then
    printf '%s\n' 'ERROR: could not isolate the preupgrade fixture' >&2
    exit 1
fi

stock_fixture() {
    local template="${1:-privilege-dsm7}"

    rm -rf -- "${PACKAGE_ROOT}" "${PACKAGE_VAR}"
    mkdir -p "${CONF}" "${PACKAGE_ROOT}/scripts" "${PACKAGE_VAR}"
    ln -s "${PACKAGE_VAR}" "${PACKAGE_ROOT}/var"
    cp -- "${FILES}/${template}" "${CONF}/privilege"
}

managed_fixture() {
    local template="${1:-privilege-dsm7}"

    stock_fixture "${template}"
    mkdir "${CONTROL}"
    cp -- "${FILES}/${template}" "${CONF}/privilege.bootstrap-package"
    cp -- "${FILES}/privilege-dsm7.root" "${CONF}/privilege.bootstrap-root"
    touch "${CONF}/root-payload.manifest" \
        "${PACKAGE_ROOT}/scripts/tailscale-synology-bootstrap"
}

check_hook() {
    local name="$1"
    local reason="$2"
    local dsm="${3-7}"
    local old_version="${4:-1.106.7-700106166}"
    local output status=0
    local -a dsm_env=()

    if [ -n "${dsm}" ]; then
        dsm_env=("SYNOPKG_DSM_VERSION_MAJOR=${dsm}")
    fi
    output="$(env -i "${dsm_env[@]}" \
        SYNOPKG_OLD_PKGVER="${old_version}" \
        TAILSCALE_SYNOLOGY_PACKAGE_ROOT="${TEST_ROOT}/decoy" \
        SYNOPKG_PKGVAR="${TEST_ROOT}/decoy-var" \
        SYNOPKG_TEMP_LOGFILE="${DSM_LOG}" \
        /bin/sh "${HOOK}" 2>&1)" || status=$?
    if [ -e "${DSM_LOG}" ]; then
        printf 'FAIL: %s wrote to the DSM log path\n' "${name}" >&2
        exit 1
    fi
    if [ -z "${reason}" ]; then
        if [ "${status}" -ne 0 ] || [ -n "${output}" ]; then
            printf 'FAIL: %s (status %s)\n%s\n' "${name}" "${status}" "${output}" >&2
            exit 1
        fi
    elif [ "${status}" -ne 1 ] || [[ "${output}" != *"${reason}"* ]]; then
        printf 'FAIL: %s (status %s)\n%s\n' "${name}" "${status}" "${output}" >&2
        exit 1
    fi
    printf 'PASS: %s\n' "${name}"
}

stock_fixture
check_hook 'stock DSM 7 sideload' '' 7 1.106.7-700106007
check_hook 'stock entry with missing DSM major' '' '' 1.106.7-700106007
stock_fixture privilege-dsm7.for-package-center
check_hook 'stock Package Center package' '' 7 1.106.7-720106007

managed_fixture
check_hook 'unapproved managed package' ''
check_hook 'managed upgrade with missing DSM major blocks' 'cannot verify DSM 7' ''
check_hook 'managed upgrade with malformed DSM major blocks' 'cannot verify DSM 7' '7.4'
check_hook 'managed upgrade with unsupported DSM major blocks' 'cannot verify DSM 7' 8
touch "${CONTROL}/root-bootstrap.state"
check_hook 'DSM 6 retains the no-op hook path' '' 6
check_hook 'approval blocks even in package-user mode' 'approval is still present'
cp -- "${FILES}/privilege-dsm7.root" "${CONF}/privilege"
check_hook 'stopped root-approved installation blocks' 'approval is still present'
rm -- "${CONTROL}/root-bootstrap.state"
ln -s "${TEST_ROOT}/missing" "${CONTROL}/root-bootstrap.state"
check_hook 'dangling approval link blocks' 'approval is still present'
rm -- "${CONTROL}/root-bootstrap.state"

check_hook 'root mode with absent approval blocks' 'active privilege differs'
cp -- "${CONF}/privilege" "${CONF}/privilege.bootstrap-package"
check_hook 'matching root configuration and template block' 'unrecognized installed package-user privilege template'
printf '%s\n' '    "run-as": "package"' >"${CONF}/privilege.bootstrap-package"
cp -- "${CONF}/privilege.bootstrap-package" "${CONF}/privilege"
check_hook 'matching incomplete configuration and template block' 'unrecognized installed package-user privilege template'

managed_fixture privilege-dsm7.for-package-center
transactions="${CONTROL}/transactions"
mkdir -m 0700 "${transactions}"
check_hook 'restored legacy package with readable empty transaction directory' ''
mkdir "${transactions}/active-123"
touch "${transactions}/active-123/state.present"
check_hook 'interrupted transaction blocks' 'transaction directory is not empty'
rm -- "${transactions}/active-123/state.present"
rmdir "${transactions}/active-123"
touch "${transactions}/.hidden"
check_hook 'hidden transaction entry blocks' 'transaction directory is not empty'
rm -- "${transactions}/.hidden"

# Simulate an inspection error and the visibility of another user's 0700
# directory using copies confined to the fixture. The directory mode stays real.
find_error_hook="${TEST_ROOT}/preupgrade-find-error"
sed '/^PATH=/i\
find() { return 42; }
' "${HOOK}" >"${find_error_hook}"
HOOK="${find_error_hook}" check_hook 'transaction inspection failure blocks' \
    'cannot inspect the root bootstrap transaction directory'

private_hook="${TEST_ROOT}/preupgrade-private"
# shellcheck disable=SC2016
sed '/^inspectable_directory() {/a\
    [ "$1" != "${root_control}/transactions" ] || return 1
' "${HOOK}" >"${private_hook}"
HOOK="${private_hook}" check_hook 'restored r4 package with private 0700 transaction directory' ''
HOOK="${private_hook}" check_hook 'restored r5 Package Center package with private 0700 transaction directory' \
    '' 7 1.106.7-720106167
HOOK="${private_hook}" check_hook 'restored r2 package with private 0700 transaction directory' '' 7 1.106.7-700106164
HOOK="${private_hook}" check_hook 'restored r3 package with private 0700 transaction directory' '' 7 1.106.7-700106165
HOOK="${private_hook}" check_hook 'identified r1 fork with private 0700 transaction directory' '' 7 1.106.7-720106007
mv -- "${CONF}/root-payload.manifest" "${TEST_ROOT}/manifest"
HOOK="${private_hook}" check_hook 'stock-colliding r1 ID with incomplete fork layout blocks' \
    'cannot verify the r1 root bootstrap layout' 7 1.106.7-720106007
mv -- "${TEST_ROOT}/manifest" "${CONF}/root-payload.manifest"
HOOK="${private_hook}" check_hook 'unknown fork version with private transaction directory blocks' \
    'cannot inspect the root bootstrap transaction directory' 7 1.106.8-700106172

check_hook 'r6 sideload blocks even an empty readable transaction directory' \
    'r6 root bootstrap transaction directory is still present' 7 1.106.7-700106168
HOOK="${private_hook}" check_hook 'r6 Package Center blocks even a private transaction directory' \
    'r6 root bootstrap transaction directory is still present' 7 1.106.7-720106168

chmod 000 "${transactions}"
if [ ! -r "${transactions}" ]; then
    check_hook 'unreadable transaction directory with unexpected mode blocks' \
        'cannot inspect the root bootstrap transaction directory'
fi
chmod 0700 "${transactions}"
rmdir "${transactions}"
check_hook 'restored r6 without a transaction directory' '' 7 1.106.7-720106168
ln -s "${TEST_ROOT}/missing" "${transactions}"
check_hook 'linked transaction directory blocks' 'invalid root bootstrap transaction directory'
rm -- "${transactions}"

touch "${PACKAGE_VAR}/root-bootstrap.state"
check_hook 'legacy approval through the DSM var link blocks' 'legacy root bootstrap approval'
rm -- "${PACKAGE_VAR}/root-bootstrap.state"

printf 'unsupported\n' >"${CONF}/privilege"
check_hook 'unknown active privilege blocks' 'active privilege differs'
rm -- "${CONF}/privilege"
check_hook 'missing active privilege blocks' 'cannot read the installed privilege file'
ln -s "${CONF}/privilege.bootstrap-package" "${CONF}/privilege"
check_hook 'linked active privilege blocks' 'cannot read the installed privilege file'
rm -- "${CONF}/privilege"
ln "${CONF}/privilege.bootstrap-package" "${CONF}/privilege"
check_hook 'hard-linked privilege files block' 'cannot read the installed privilege file'
rm -- "${CONF}/privilege"
cp -- "${CONF}/privilege.bootstrap-package" "${CONF}/privilege"

chmod 000 "${CONF}/privilege.bootstrap-package" "${CONTROL}"
if [ ! -r "${CONTROL}" ]; then
    check_hook 'unreadable root control blocks' 'cannot inspect the installed root control directory'
fi
chmod 0755 "${CONTROL}"
if [ ! -r "${CONF}/privilege.bootstrap-package" ]; then
    check_hook 'unreadable package template blocks' 'cannot read the installed privilege file'
fi
chmod 0644 "${CONF}/privilege.bootstrap-package"
rm -- "${CONF}/privilege.bootstrap-package"
check_hook 'missing package template blocks' 'cannot read the installed privilege file'
ln -s "${CONF}/privilege" "${CONF}/privilege.bootstrap-package"
check_hook 'linked package template blocks' 'cannot read the installed privilege file'

rmdir "${CONTROL}"
check_hook 'managed markers detect missing control even with a stock-colliding ID' \
    'cannot inspect the installed root control directory' 7 1.106.7-700106007
mkdir "${TEST_ROOT}/target-control"
ln -s "${TEST_ROOT}/target-control" "${CONTROL}"
check_hook 'linked root control blocks' 'cannot inspect the installed root control directory'

stock_fixture
check_hook 'reserved sideload version with all fork markers missing blocks' \
    'cannot inspect the installed root control directory'
check_hook 'reserved Package Center version with all fork markers missing blocks' \
    'cannot inspect the installed root control directory' 7 1.106.7-720106167
mv -- "${CONF}" "${TEST_ROOT}/target-conf"
ln -s "${TEST_ROOT}/target-conf" "${CONF}"
check_hook 'linked configuration directory blocks' 'cannot inspect installed package directory'
