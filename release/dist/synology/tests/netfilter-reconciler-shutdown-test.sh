#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
RECONCILER="${SCRIPT_DIR}/../files/scripts/tailscale-netfilter-reconciler"
TEST_ROOT="$(mktemp -d)"
RUNNER_PID=""
CHILD_PID=""

fail() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

cleanup() {
    for pid in "${RUNNER_PID}" "${CHILD_PID}"; do
        if [ -n "${pid}" ] && kill -0 "${pid}" 2>/dev/null; then
            kill -KILL "${pid}" 2>/dev/null || true
        fi
    done
    if [ -n "${RUNNER_PID}" ]; then
        wait "${RUNNER_PID}" 2>/dev/null || true
    fi
    rm -rf -- "${TEST_ROOT}"
}

trap cleanup EXIT

cat >"${TEST_ROOT}/tailscale" <<'MOCK'
#!/bin/bash
set -eu

[ "$#" -eq 3 ]
[ "$1" = "--socket=${MOCK_ROOT}/tailscaled.sock" ]
[ "$2" = debug ]
[ "$3" = reconcile-synology-netfilter ]
printf '%s\n' "$$" >"${MOCK_ROOT}/request-pid"
if [ "${MOCK_BLOCK_REQUEST}" = 1 ]; then
    exec sleep 30
fi
MOCK

chmod 0755 "${TEST_ROOT}/tailscale"

for block_request in 0 1; do
    request_pid_file="${TEST_ROOT}/request-pid"
    pid_file="${TEST_ROOT}/reconciler.pid"
    health_file="${TEST_ROOT}/reconciler.health"
    rm -f -- "${request_pid_file}"

    MOCK_ROOT="${TEST_ROOT}" \
    MOCK_BLOCK_REQUEST="${block_request}" \
    TAILSCALE_RECONCILER_TAILSCALE_BIN="${TEST_ROOT}/tailscale" \
    TAILSCALE_RECONCILER_SOCKET_FILE="${TEST_ROOT}/tailscaled.sock" \
    TAILSCALE_RECONCILER_RUNTIME_DIR="${TEST_ROOT}" \
    TAILSCALE_SYNOLOGY_TEST_MODE=1 \
    TAILSCALE_RECONCILER_LOGGER_BIN=/bin/true \
    TAILSCALE_SYNOLOGY_RECONCILER_BOOT_INTERVAL=30 \
        bash "${RECONCILER}" &
    RUNNER_PID=$!
    (umask 077 && printf '%s\n' "${RUNNER_PID}" >"${pid_file}")

    for ((attempt = 0; attempt < 50; attempt++)); do
        children=()
        read -ra children 2>/dev/null <"/proc/${RUNNER_PID}/task/${RUNNER_PID}/children" || true
        for pid in "${children[@]}"; do
            if [ -r "/proc/${pid}/cmdline" ] &&
                tr '\0' ' ' <"/proc/${pid}/cmdline" 2>/dev/null | grep -q '^sleep 30 '; then
                CHILD_PID="${pid}"
                break
            fi
        done
        if [ -n "${CHILD_PID}" ]; then
            break
        fi
        sleep 0.1
    done

    [ -n "${CHILD_PID}" ] || fail 'worker did not start its long-running child'
    [ -s "${request_pid_file}" ] || fail 'worker did not invoke the LocalAPI action'
    request_pid="$(cat "${request_pid_file}")"
    if [ "${block_request}" = 1 ]; then
        [ "${request_pid}" = "${CHILD_PID}" ] || fail 'blocked child is not the request'
        [ "$(cat "${health_file}")" = "${RUNNER_PID} 0 0 0" ] ||
            fail 'a blocked request was counted as a completion'
    else
        [ "${request_pid}" != "${CHILD_PID}" ] || fail 'idle child is not the interval sleep'
        [ "$(cat "${health_file}")" = "${RUNNER_PID} 1 0 0" ] ||
            fail 'health state was not updated after the successful request'
    fi

    kill -TERM "${RUNNER_PID}"
    for ((attempt = 0; attempt < 30; attempt++)); do
        if ! kill -0 "${RUNNER_PID}" 2>/dev/null; then
            break
        fi
        sleep 0.1
    done

    ! kill -0 "${RUNNER_PID}" 2>/dev/null || fail 'worker remained live after SIGTERM'
    wait "${RUNNER_PID}" || fail 'worker exited with an error after SIGTERM'
    RUNNER_PID=""

    ! kill -0 "${CHILD_PID}" 2>/dev/null || fail 'child remained live after worker exit'
    CHILD_PID=""
    [ ! -e "${pid_file}" ] || fail 'worker left its owned PID file'
    [ ! -e "${health_file}" ] || fail 'worker left its owned health file'
    ! compgen -G "${health_file}.tmp.*" >/dev/null || fail 'worker left a temporary health file'
done

printf 'PASS: SIGTERM interrupts the worker during idle sleep and a blocked LocalAPI request\n'
