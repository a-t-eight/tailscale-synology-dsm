#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
RECONCILER="${SCRIPT_DIR}/../files/scripts/tailscale-netfilter-reconciler"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

fail() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

RUNTIME_DIR="${TEST_ROOT}/runtime"
HEALTH_FILE="${RUNTIME_DIR}/reconciler.health"
mkdir -m 0700 -- "${RUNTIME_DIR}"

cat >"${TEST_ROOT}/tailscale" <<'MOCK'
#!/bin/bash
set -eu

# Reject any direct preference mutation, read, or alternate action.
[ "$#" -eq 3 ]
[ "$1" = "--socket=${MOCK_ROOT}/tailscaled.sock" ]
[ "$2" = debug ]
[ "$3" = reconcile-synology-netfilter ]
printf '%s\n' "$*" >>"${MOCK_ROOT}/commands"
printf '%s\n' "${PPID}" >"${MOCK_ROOT}/worker-pid"
health_file="${MOCK_ROOT}/runtime/reconciler.health"
iteration="$(wc -l <"${MOCK_ROOT}/commands")"
if [ "${MOCK_HEALTH_WRITE_FAILURE}" = 1 ] && [ "${iteration}" = 2 ]; then
    [ -L "${health_file}" ]
    [ "$(cat "${MOCK_ROOT}/protected")" = protected ]
    rm -- "${health_file}"
    mv -- "${MOCK_ROOT}/health-before-failure" "${health_file}"
fi

[ "$(stat -c '%a:%h' -- "${health_file}")" = "600:1" ]
cat "${health_file}" >>"${MOCK_ROOT}/health-snapshots"

if [ "${MOCK_HEALTH_WRITE_FAILURE}" = 1 ] && [ "${iteration}" = 1 ]; then
    mv -- "${health_file}" "${MOCK_ROOT}/health-before-failure"
    ln -s -- "${MOCK_ROOT}/protected" "${health_file}"
fi

case "${iteration}" in
1|2)
    printf 'mock daemon could not reconcile netfilter\n' >&2
    exit 7
    ;;
esac
MOCK

cat >"${TEST_ROOT}/logger" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >>"${MOCK_ROOT}/logger.log"
if [ "${*: -1}" = stopped ]; then
    cat "${MOCK_ROOT}/runtime/reconciler.health" >>"${MOCK_ROOT}/health-snapshots"
fi
MOCK

chmod 0755 "${TEST_ROOT}/tailscale" "${TEST_ROOT}/logger"

# A stale file from an older package cannot cause a settings change.
touch "${TEST_ROOT}/repair.pending"

run_worker() {
    MOCK_ROOT="${TEST_ROOT}" \
    MOCK_HEALTH_WRITE_FAILURE="${2:-0}" \
    TAILSCALE_RECONCILER_PKGVAR="${TEST_ROOT}" \
    TAILSCALE_RECONCILER_TAILSCALE_BIN="${TEST_ROOT}/tailscale" \
    TAILSCALE_RECONCILER_SOCKET_FILE="${TEST_ROOT}/tailscaled.sock" \
    TAILSCALE_RECONCILER_RUNTIME_DIR="$1" \
    TAILSCALE_RECONCILER_PENDING_FILE="${TEST_ROOT}/repair.pending" \
    TAILSCALE_RECONCILER_LOGGER_BIN="${TEST_ROOT}/logger" \
    TAILSCALE_SYNOLOGY_TEST_MODE=1 \
    TAILSCALE_SYNOLOGY_RECONCILER_TEST_MAX_ITERATIONS=4 \
    TAILSCALE_SYNOLOGY_RECONCILER_TEST_NO_SLEEP=1 \
        bash "${RECONCILER}" >"${TEST_ROOT}/output" 2>&1
}

# Counters from an older worker cannot be reused by the new worker.
printf '999999 100 50 7\n' >"${HEALTH_FILE}"
chmod 0600 "${HEALTH_FILE}"
run_worker "${RUNTIME_DIR}"

[ "$(wc -l <"${TEST_ROOT}/commands")" -eq 4 ] ||
    fail 'worker did not poll with the exact LocalAPI action on every iteration'

[ "$(grep -c 'daemon.warning -- netfilter reconciliation request failed' "${TEST_ROOT}/logger.log")" -eq 1 ] ||
    fail 'repeated request failures were not logged once'

[ "$(grep -c 'daemon.info -- netfilter reconciliation requests are succeeding again' "${TEST_ROOT}/logger.log")" -eq 1 ] ||
    fail 'successful retry was not logged once'

grep -Fq -- 'mock daemon could not reconcile netfilter' "${TEST_ROOT}/output" ||
    fail 'CLI error was not surfaced'

grep -Fq -- 'daemon.info -- started:' "${TEST_ROOT}/logger.log" ||
    fail 'worker startup was not logged'

grep -Fq -- 'daemon.info -- entered boot reconciliation phase' "${TEST_ROOT}/logger.log" ||
    fail 'worker boot phase was not logged'

grep -Fq -- 'daemon.info -- stopped' "${TEST_ROOT}/logger.log" ||
    fail 'worker stop was not logged'

[ -e "${TEST_ROOT}/repair.pending" ] ||
    fail 'worker used the old repair marker'

[ ! -e "${TEST_ROOT}/tailscale-netfilter-reconciler.log" ] ||
    fail 'worker created a package-data log'

worker_pid="$(cat "${TEST_ROOT}/worker-pid")"
printf '%s\n' \
    "${worker_pid} 0 0 0" \
    "${worker_pid} 1 1 7" \
    "${worker_pid} 2 2 7" \
    "${worker_pid} 3 2 0" \
    "${worker_pid} 4 2 0" >"${TEST_ROOT}/expected-health"
diff -u "${TEST_ROOT}/expected-health" "${TEST_ROOT}/health-snapshots" ||
    fail 'worker health did not report each completion and accumulated failure'
[ -z "$(ls -A -- "${RUNTIME_DIR}")" ] ||
    fail 'worker left health state after exit'

protected_file="${TEST_ROOT}/protected"
printf 'protected\n' >"${protected_file}"
chmod 0600 "${protected_file}"

for unsafe in symlink hardlink mode fifo directory; do
    case "${unsafe}" in
    symlink) ln -s -- "${protected_file}" "${HEALTH_FILE}" ;;
    hardlink) ln -- "${protected_file}" "${HEALTH_FILE}" ;;
    mode) install -m 0644 -- "${protected_file}" "${HEALTH_FILE}" ;;
    fifo) mkfifo -m 0600 -- "${HEALTH_FILE}" ;;
    directory) mkdir -m 0700 -- "${HEALTH_FILE}" ;;
    esac

    if run_worker "${RUNTIME_DIR}"; then
        fail "worker accepted unsafe health state: ${unsafe}"
    fi
    [ -e "${HEALTH_FILE}" ] &&
        [ "$(ls -A -- "${RUNTIME_DIR}")" = "reconciler.health" ] ||
        fail "worker changed unsafe health state: ${unsafe}"
    if [ "${unsafe}" = directory ]; then
        rmdir -- "${HEALTH_FILE}"
    else
        rm -- "${HEALTH_FILE}"
    fi
done

ln -s -- "${RUNTIME_DIR}" "${TEST_ROOT}/runtime-link"
if run_worker "${TEST_ROOT}/runtime-link"; then
    fail 'worker accepted a runtime directory symlink'
fi
chmod 0755 "${RUNTIME_DIR}"
if run_worker "${RUNTIME_DIR}"; then
    fail 'worker accepted an unsafe runtime directory mode'
fi
if run_worker ""; then
    fail 'test worker ran without an isolated runtime directory'
fi

[ "$(cat "${protected_file}")" = protected ] ||
    fail 'unsafe health handling changed another file'
[ -z "$(ls -A -- "${RUNTIME_DIR}")" ] ||
    fail 'unsafe runtime directory handling wrote health state'
[ "$(wc -l <"${TEST_ROOT}/commands")" -eq 4 ] ||
    fail 'worker invoked LocalAPI before initializing health'

rm -- "${TEST_ROOT}/commands" "${TEST_ROOT}/health-snapshots" "${TEST_ROOT}/logger.log"
chmod 0700 "${RUNTIME_DIR}"
run_worker "${RUNTIME_DIR}" 1

worker_pid="$(cat "${TEST_ROOT}/worker-pid")"
printf '%s\n' \
    "${worker_pid} 0 0 0" \
    "${worker_pid} 0 0 0" \
    "${worker_pid} 2 2 7" \
    "${worker_pid} 3 2 0" \
    "${worker_pid} 4 2 0" >"${TEST_ROOT}/expected-health"
diff -u "${TEST_ROOT}/expected-health" "${TEST_ROOT}/health-snapshots" ||
    fail 'worker did not retain counters across a health write failure'
[ "$(grep -c 'daemon.warning -- could not write netfilter reconciler health state' "${TEST_ROOT}/logger.log")" -eq 1 ] ||
    fail 'health write failure was not logged'
[ "$(cat "${protected_file}")" = protected ] ||
    fail 'health write failure changed another file'
[ -z "$(ls -A -- "${RUNTIME_DIR}")" ] ||
    fail 'health write recovery left runtime state after exit'

printf 'PASS: worker polls only the write-protected action and reports secure per-request health\n'
