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

cat >"${TEST_ROOT}/tailscale" <<'MOCK'
#!/bin/bash
set -eu

# Reject any direct preference mutation, read, or alternate action.
[ "$#" -eq 3 ]
[ "$1" = "--socket=${MOCK_ROOT}/tailscaled.sock" ]
[ "$2" = debug ]
[ "$3" = reconcile-synology-netfilter ]
printf '%s\n' "$*" >>"${MOCK_ROOT}/commands"

case "$(wc -l <"${MOCK_ROOT}/commands")" in
1|2)
    printf 'mock daemon could not reconcile netfilter\n' >&2
    exit 1
    ;;
esac
MOCK

cat >"${TEST_ROOT}/logger" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >>"${MOCK_ROOT}/logger.log"
MOCK

chmod 0755 "${TEST_ROOT}/tailscale" "${TEST_ROOT}/logger"

# A stale file from an older package cannot cause a settings change.
touch "${TEST_ROOT}/repair.pending"

MOCK_ROOT="${TEST_ROOT}" \
TAILSCALE_RECONCILER_PKGVAR="${TEST_ROOT}" \
TAILSCALE_RECONCILER_TAILSCALE_BIN="${TEST_ROOT}/tailscale" \
TAILSCALE_RECONCILER_SOCKET_FILE="${TEST_ROOT}/tailscaled.sock" \
TAILSCALE_RECONCILER_PID_FILE="${TEST_ROOT}/reconciler.pid" \
TAILSCALE_RECONCILER_PENDING_FILE="${TEST_ROOT}/repair.pending" \
TAILSCALE_RECONCILER_LOGGER_BIN="${TEST_ROOT}/logger" \
TAILSCALE_SYNOLOGY_TEST_MODE=1 \
TAILSCALE_SYNOLOGY_RECONCILER_TEST_MAX_ITERATIONS=4 \
TAILSCALE_SYNOLOGY_RECONCILER_TEST_NO_SLEEP=1 \
    bash "${RECONCILER}" >"${TEST_ROOT}/output" 2>&1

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

printf 'PASS: worker polls only the write-protected action and retries daemon failures\n'
