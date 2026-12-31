#!/bin/bash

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

cleanup() {
    rm -rf -- "${TEST_ROOT}"
}

trap cleanup EXIT

DEFINITIONS="${TEST_ROOT}/start-stop-definitions.sh"
STDOUT_FILE="${TEST_ROOT}/stdout"
STDERR_FILE="${TEST_ROOT}/stderr"

mkdir -p \
    "${TEST_ROOT}/package/conf/root-control" \
    "${TEST_ROOT}/package/scripts" \
    "${TEST_ROOT}/proc" \
    "${TEST_ROOT}/pkgvar" \
    "${TEST_ROOT}/pkgdest/bin"

cat >"${TEST_ROOT}/pkgdest/bin/tailscaled" <<'TAILSCALED'
#!/bin/sh
exit 0
TAILSCALED

cat >"${TEST_ROOT}/unrelated" <<'UNRELATED'
#!/bin/sh
exit 0
UNRELATED

cat >"${TEST_ROOT}/package/scripts/tailscale-netfilter-reconciler" <<'RECONCILER'
#!/bin/bash
exit 0
RECONCILER

cat >"${TEST_ROOT}/package/scripts/tailscale-synology-bootstrap" <<'BOOTSTRAP'
#!/bin/bash
printf '%s\n' "$1" >"${TAILSCALE_TEST_BOOTSTRAP_CALL}"
test "$1" = verify-current
BOOTSTRAP

printf 'state\n' >"${TEST_ROOT}/package/conf/root-control/root-bootstrap.state"
printf 'manifest\n' >"${TEST_ROOT}/package/conf/root-payload.manifest"
printf 'root privilege\n' >"${TEST_ROOT}/package/conf/privilege"
printf 'root privilege\n' >"${TEST_ROOT}/package/conf/privilege.bootstrap-root"

chmod 0755 \
    "${TEST_ROOT}/pkgdest/bin/tailscaled" \
    "${TEST_ROOT}/unrelated" \
    "${TEST_ROOT}/package/scripts/tailscale-synology-bootstrap" \
    "${TEST_ROOT}/package/scripts/tailscale-netfilter-reconciler"

awk '
    /^case \$1 in/ {
        exit
    }

    {
        print
    }
' "${START_STOP_SOURCE}" >"${DEFINITIONS}"

set +e

# The single-quoted script is intentionally expanded by the nested Bash.
# shellcheck disable=SC2016
env \
    SYNOPKG_DSM_VERSION_MAJOR=7 \
    SYNOPKG_PKGVAR="${TEST_ROOT}/pkgvar" \
    SYNOPKG_PKGDEST="${TEST_ROOT}/pkgdest" \
    SYNOPKG_PKGNAME=Tailscale \
    TAILSCALE_SYNOLOGY_PACKAGE_ROOT="${TEST_ROOT}/package" \
    TAILSCALE_SYNOLOGY_RUNTIME_DIR="${TEST_ROOT}/run/tailscale-synology" \
    TAILSCALE_SYNOLOGY_PROC_ROOT="${TEST_ROOT}/proc" \
    TAILSCALE_SYNOLOGY_TEST_MODE=1 \
    TAILSCALE_TEST_BOOTSTRAP_CALL="${TEST_ROOT}/bootstrap-call" \
    bash -u -c '
        source "$1"

        secure_root_path() {
            return 0
        }

        secure_root_regular_file() {
            return 0
        }

        bootstrap_state_value() {
            case "$1" in
            schema) printf "2\n" ;;
            mode) printf "root\n" ;;
            manifest_sha256) printf "manifest-hash\n" ;;
            esac
        }

        manifest_file_digest() {
            case "$1" in
            target/bin/tailscaled) printf "tailscaled-hash\n" ;;
            conf/privilege.bootstrap-root) printf "privilege-hash\n" ;;
            scripts/tailscale-synology-bootstrap) printf "bootstrap-hash\n" ;;
            *) return 1 ;;
            esac
        }

        sha256_file() {
            case "$1" in
            "$ROOT_PAYLOAD_MANIFEST") printf "manifest-hash\n" ;;
            "$SYNOPKG_PKGDEST/bin/tailscaled") printf "tailscaled-hash\n" ;;
            "$ROOT_PRIVILEGE_TEMPLATE") printf "privilege-hash\n" ;;
            "$BOOTSTRAP_SCRIPT") printf "bootstrap-hash\n" ;;
            *) return 1 ;;
            esac
        }

        if ! bootstrap_is_current; then
            printf "ERROR: complete payload verification was rejected\n" >&2
            exit 58
        fi

        if [ "$(cat "$TAILSCALE_TEST_BOOTSTRAP_CALL")" != verify-current ]; then
            printf "ERROR: lifecycle did not invoke complete payload verifier\n" >&2
            exit 59
        fi

        printf "payload-verification-pass\n"

        mkdir -p "$RECONCILER_RUNTIME_DIR"
        chmod 0700 "$RECONCILER_RUNTIME_DIR"

        printf "%s\n" \
            "$NETFILTER_LOCALAPI_ATTEMPTS" \
            "$TUN_WAIT_ATTEMPTS" \
            "$TUN_WAIT_SECONDS" \
            "$RECONCILER_START_ATTEMPTS" \
            "$BOOTSTRAP_COMMAND" \
            "$BOOTSTRAP_STATE_FILE" \
            "$RECONCILER_RUNTIME_DIR" \
            "$RECONCILER_PID_FILE" \
            "$RECONCILER_HEALTH_FILE" \
            "$RECONCILER_PENDING_FILE" \
            "$SOCKET_FILE" \
            "${RECONCILER_LOG_FILE-unset}"

        mkdir -p "$PROC_ROOT/$$"

        printf "%s\n" "$$" >"$PID_FILE"
        ln -sfn "$2/unrelated" "$PROC_ROOT/$$/exe"

        if daemon_status; then
            printf "ERROR: unrelated process accepted as tailscaled\n" >&2
            exit 41
        fi

        printf "%s\n" "$$" >"$PID_FILE"
        ln -sfn "$SYNOPKG_PKGDEST/bin/tailscaled" "$PROC_ROOT/$$/exe"

        if ! daemon_status; then
            printf "ERROR: matching tailscaled process was rejected\n" >&2
            exit 42
        fi

        printf "%s\n" "$$" >"$RECONCILER_PID_FILE"
        chmod 0600 "$RECONCILER_PID_FILE"
        printf "%s\0" /bin/bash "$2/unrelated" >"$PROC_ROOT/$$/cmdline"

        if reconciler_status; then
            printf "ERROR: unrelated process accepted as reconciler\n" >&2
            exit 43
        fi

        if [ ! -e "$RECONCILER_PID_FILE" ]; then
            printf "ERROR: reconciler status removed a stale PID file\n" >&2
            exit 48
        fi

        printf "%s\n" "$$" >"$RECONCILER_PID_FILE"
        chmod 0600 "$RECONCILER_PID_FILE"
        printf "%s\0" /bin/bash "$RECONCILER_SCRIPT" >"$PROC_ROOT/$$/cmdline"

        if ! reconciler_status; then
            printf "ERROR: matching reconciler process was rejected\n" >&2
            exit 44
        fi

        printf "%s 1 0 0\n" "$$" >"$RECONCILER_HEALTH_FILE"
        chmod 0600 "$RECONCILER_HEALTH_FILE"
        if cleanup_stale_reconciler_state >/dev/null 2>&1 ||
            [ ! -f "$RECONCILER_HEALTH_FILE" ] || [ ! -f "$RECONCILER_PID_FILE" ]; then
            printf "ERROR: stale-state cleanup accepted a live reconciler\n" >&2
            exit 64
        fi

        printf "identity-checks-pass\n"

        PROC_ROOT=/proc
        RECONCILER_START_ATTEMPTS=2

        printf "%s\n" \
            "#!/bin/bash" \
            "sleep 0.2" \
            "exit 0" \
            >"$RECONCILER_SCRIPT"

        secure_root_path() {
            return 0
        }

        id() {
            if [ "${1:-}" = "-u" ]; then
                printf "0\n"
                return 0
            fi
            command id "$@"
        }

        chown() {
            [ "$*" = "root:root $RECONCILER_PID_FILE" ]
        }

        if start_reconciler 2>/dev/null; then
            printf "ERROR: short-lived reconciler passed startup stability check\n" >&2
            exit 45
        fi

        if [ -e "$RECONCILER_HEALTH_FILE" ]; then
            printf "ERROR: startup left stale health state\n" >&2
            exit 65
        fi

        printf "stability-check-pass\n"

        printf "%s\n" \
            "#!/bin/bash" \
            "printf \"%s\\n\" \"\$\$\" >\"$2/orphan-candidate\"" \
            "trap \"exit 0\" TERM" \
            "while :; do sleep 1; done" \
            >"$RECONCILER_SCRIPT"

        chown() {
            case "${*: -1}" in
            "$RECONCILER_PID_FILE") return 1 ;;
            esac
            command chown "$@"
        }

        if start_reconciler 2>/dev/null; then
            printf "ERROR: reconciler startup accepted PID ownership failure\n" >&2
            exit 60
        fi

        orphan_pid="$(cat "$2/orphan-candidate")"
        orphan_alive=0
        kill -0 "$orphan_pid" >/dev/null 2>&1 && orphan_alive=1
        kill -KILL "$orphan_pid" >/dev/null 2>&1 || true
        wait "$orphan_pid" >/dev/null 2>&1 || true
        unset -f chown

        if [ "$orphan_alive" -ne 0 ]; then
            printf "ERROR: failed PID setup left a root reconciler running\n" >&2
            exit 61
        fi

        printf "orphan-cleanup-pass\n"

        rm -f "$RECONCILER_PID_FILE"
        printf "%s\n" \
            "#!/bin/bash" \
            "printf ready >\"$2/sigkill-ready\"" \
            "trap \"\" TERM" \
            "while :; do sleep 1; done" \
            >"$RECONCILER_SCRIPT"
        chmod 0755 "$RECONCILER_SCRIPT"

        "$RECONCILER_SCRIPT" &
        sigkill_pid=$!
        while [ ! -e "$2/sigkill-ready" ]; do
            command sleep 0.01
        done
        printf "%s\n" "$sigkill_pid" >"$RECONCILER_PID_FILE"
        printf "%s 2 1 7\n" "$sigkill_pid" >"$RECONCILER_HEALTH_FILE"
        printf "partial\n" >"$RECONCILER_HEALTH_FILE.tmp.stale1"
        chmod 0600 "$RECONCILER_PID_FILE" "$RECONCILER_HEALTH_FILE" "$RECONCILER_HEALTH_FILE.tmp.stale1"

        sleep() {
            return 0
        }

        if stop_reconciler >/dev/null 2>&1; then
            stop_status=0
        else
            stop_status=$?
        fi
        unset -f sleep
        wait "$sigkill_pid" >/dev/null 2>&1 || true

        if [ "$stop_status" -ne 0 ] || [ -e "$RECONCILER_PID_FILE" ] ||
            [ -e "$RECONCILER_HEALTH_FILE" ] || [ -e "$RECONCILER_HEALTH_FILE.tmp.stale1" ]; then
            printf "ERROR: SIGKILL shutdown did not clean stale PID and health state after exit\n" >&2
            exit 62
        fi

        printf "sigkill-cleanup-pass\n"

        id() {
            if [ "${1:-}" = "-u" ]; then
                printf "1000\n"
                return 0
            fi
            command id "$@"
        }

        daemon_pid() {
            return 1
        }

        bootstrap_is_current() {
            return 1
        }

        service_status >/dev/null 2>&1
        bootstrap_pending_status=$?

        if [ "${bootstrap_pending_status}" -ne 3 ]; then
            printf "ERROR: bootstrap-pending service status returned %s, expected 3\n" \
                "${bootstrap_pending_status}" >&2
            exit 46
        fi

        printf "bootstrap-pending-status-check-pass\n"

        daemon_pid() {
            return 0
        }

        reconciler_status() {
            return 1
        }

        service_status >/dev/null 2>&1
        privileged_status=$?

        if [ "${privileged_status}" -ne 4 ]; then
            printf "ERROR: non-root service status returned %s, expected 4\n" \
                "${privileged_status}" >&2
            exit 47
        fi

        printf "privileged-status-check-pass\n"

        rm -f "$RECONCILER_PID_FILE" "$RECONCILER_PENDING_FILE"
        rmdir "$RECONCILER_RUNTIME_DIR"

        if ensure_reconciler_runtime_dir; then
            printf "ERROR: non-root lifecycle created reconciler runtime state\n" >&2
            exit 50
        fi

        if [ -e "$RECONCILER_RUNTIME_DIR" ] || [ -L "$RECONCILER_RUNTIME_DIR" ]; then
            printf "ERROR: non-root lifecycle mutated reconciler runtime state\n" >&2
            exit 51
        fi

        id() {
            if [ "${1:-}" = "-u" ]; then
                printf "0\n"
                return 0
            fi
            command id "$@"
        }

        ln -s "$SYNOPKG_PKGVAR" "$RECONCILER_RUNTIME_DIR"
        if ensure_reconciler_runtime_dir; then
            printf "ERROR: root lifecycle accepted a runtime symlink\n" >&2
            exit 52
        fi
        rm -f "$RECONCILER_RUNTIME_DIR"

        mkdir -p "$RECONCILER_RUNTIME_DIR"
        chmod 0755 "$RECONCILER_RUNTIME_DIR"
        if ensure_reconciler_runtime_dir; then
            printf "ERROR: root lifecycle accepted an unsafe runtime mode\n" >&2
            exit 53
        fi
        chmod 0700 "$RECONCILER_RUNTIME_DIR"

        TAILSCALE_SYNOLOGY_TEST_MODE=0
        if ensure_reconciler_runtime_dir; then
            printf "ERROR: root lifecycle accepted non-root runtime ownership\n" >&2
            exit 55
        fi
        TAILSCALE_SYNOLOGY_TEST_MODE=1

        printf "999999\n" >"$RECONCILER_PID_FILE"
        chmod 0600 "$RECONCILER_PID_FILE"
        printf "pending\n" >"$RECONCILER_PENDING_FILE"
        printf "999999 3 1 0\n" >"$RECONCILER_HEALTH_FILE"
        printf "partial\n" >"$RECONCILER_HEALTH_FILE.tmp.stale1"
        chmod 0600 "$RECONCILER_PENDING_FILE" "$RECONCILER_HEALTH_FILE" "$RECONCILER_HEALTH_FILE.tmp.stale1"

        cleanup_reconciler_runtime_dir

        if [ -e "$RECONCILER_RUNTIME_DIR" ] || [ -L "$RECONCILER_RUNTIME_DIR" ]; then
            printf "ERROR: root lifecycle did not clean validated runtime state\n" >&2
            exit 54
        fi

        mkdir -p "$RECONCILER_RUNTIME_DIR"
        chmod 0700 "$RECONCILER_RUNTIME_DIR"
        printf "protected\n" >"$2/protected-health"
        chmod 0600 "$2/protected-health"
        printf "999999 3 1 0\n" >"$RECONCILER_HEALTH_FILE"
        chmod 0600 "$RECONCILER_HEALTH_FILE"
        for unsafe in symlink hardlink mode; do
            temporary="$RECONCILER_HEALTH_FILE.tmp.stale1"
            case "$unsafe" in
            symlink) ln -s "$2/protected-health" "$temporary" ;;
            hardlink) ln "$2/protected-health" "$temporary" ;;
            mode) install -m 0644 "$2/protected-health" "$temporary" ;;
            esac
            if cleanup_reconciler_runtime_dir || [ ! -e "$temporary" ] ||
                [ ! -e "$RECONCILER_HEALTH_FILE" ] || [ "$(cat "$2/protected-health")" != protected ]; then
                printf "ERROR: lifecycle mutated unsafe temporary health state (%s)\n" "$unsafe" >&2
                exit 66
            fi
            rm -f "$temporary"
        done
        rm -f "$RECONCILER_HEALTH_FILE"

        printf "partial\n" >"$temporary"
        chmod 0600 "$temporary"
        if ! (
            TAILSCALE_SYNOLOGY_TEST_MODE=0
            stat() {
                case "$2" in
                %u) printf "0\n" ;;
                %g)
                    if [ "$4" = "$temporary" ]; then
                        printf "65534\n"
                    else
                        printf "0\n"
                    fi
                    ;;
                *) command stat "$@" ;;
                esac
            }
            cleanup_stale_reconciler_state
        ) || [ -e "$temporary" ]; then
            printf "ERROR: lifecycle left a root-owned temporary file with a non-root group\n" >&2
            exit 67
        fi

        ln -s "$SYNOPKG_PKGVAR" "$RECONCILER_PENDING_FILE"

        if ! ensure_reconciler_runtime_dir; then
            printf "ERROR: obsolete pending marker blocked startup\n" >&2
            exit 63
        fi

        if cleanup_reconciler_runtime_dir; then
            printf "ERROR: root lifecycle accepted a pending-marker symlink\n" >&2
            exit 56
        fi

        if [ ! -L "$RECONCILER_PENDING_FILE" ]; then
            printf "ERROR: rejected pending-marker symlink was mutated\n" >&2
            exit 57
        fi

        rm -f "$RECONCILER_PENDING_FILE"
        rmdir "$RECONCILER_RUNTIME_DIR"

        printf "runtime-contract-check-pass\n"

        service_status >/dev/null 2>&1
        degraded_status=$?

        if [ "${degraded_status}" -ne 4 ]; then
            printf "ERROR: root degraded service status returned %s, expected 4\n" \
                "${degraded_status}" >&2
            exit 49
        fi

        printf "degraded-status-check-pass\n"

        daemon_running=0
        reconciler_running=0
        bootstrap_current=0
        localapi_ready=1
        reconciler_start_result=0
        routing_result=0
        routing_policy_result=0
        actions=""

        daemon_pid() {
            [ "$daemon_running" -eq 1 ]
        }

        reconciler_status() {
            [ "$reconciler_running" -eq 1 ]
        }

        bootstrap_is_current() {
            [ "$bootstrap_current" -eq 1 ]
        }

        ensure_reconciler_runtime_dir() {
            return 0
        }

        ensure_tun_created() {
            actions+=" tun"
        }

        apply_routing_sysctls() {
            actions+=" routing"
            return "$routing_result"
        }

        check_netfilter_prerequisites() {
            actions+=" netfilter"
        }

        check_routing_policy_before_daemon() {
            actions+=" routing-policy"
            return "$routing_policy_result"
        }

        start_daemon() {
            actions+=" start-daemon"
        }

        wait_for_status() {
            return 0
        }

        wait_for_localapi() {
            actions+=" localapi"
            [ "$localapi_ready" -eq 1 ]
        }

        start_reconciler() {
            actions+=" start-reconciler"
            [ "$reconciler_start_result" -eq 0 ] || return "$reconciler_start_result"
            reconciler_running=1
        }

        stop_daemon() {
            actions+=" stop-daemon"
        }

        check_service_status() {
            local actual=0
            service_status >"$2" 2>&1 || actual=$?
            if [ "$actual" -ne "$1" ]; then
                printf "ERROR: service status returned %s, expected %s\n" "$actual" "$1" >&2
                cat "$2" >&2
                exit 64
            fi
        }

        check_start() {
            local actual=0
            actions=""
            start_service >"$3" 2>&1 || actual=$?
            if [ "$actual" -ne "$1" ] || [ "$actions" != "$2" ]; then
                printf "ERROR: start returned %s and ran [%s], expected %s and [%s]\n" \
                    "$actual" "$actions" "$1" "$2" >&2
                cat "$3" >&2
                exit 65
            fi
        }

        check_start 0 "" "$2/start-result"
        grep -q "requires administrator bootstrap" "$2/start-result" || exit 66
        bootstrap_current=1
        check_service_status 3 "$2/status-result"

        reconciler_running=1
        check_service_status 4 "$2/status-result"
        daemon_running=1
        check_service_status 0 "$2/status-result"
        check_start 0 "" "$2/start-result"

        reconciler_running=0
        check_start 0 " localapi start-reconciler" "$2/start-result"
        check_service_status 0 "$2/status-result"

        reconciler_running=0
        reconciler_start_result=1
        check_start 1 " localapi start-reconciler" "$2/start-result"
        check_service_status 4 "$2/status-result"

        localapi_ready=0
        check_start 1 " localapi" "$2/start-result"
        localapi_ready=1

        bootstrap_current=0
        check_start 1 "" "$2/start-result"
        grep -q "requires administrator bootstrap" "$2/start-result" || exit 67
        bootstrap_current=1

        daemon_running=0
        routing_result=1
        check_start 1 " tun routing" "$2/start-result"
        routing_result=0
        routing_policy_result=1
        check_start 1 " tun routing netfilter routing-policy" "$2/start-result"
        routing_policy_result=0
        check_start 1 " tun routing netfilter routing-policy start-daemon localapi start-reconciler stop-daemon" "$2/start-result"

        printf "repeat-start-checks-pass\n"

        daemon_status() {
            [ "$daemon_running" -eq 1 ]
        }

        stop_reconciler() {
            actions+=" stop-reconciler"
            [ "$reconciler_running" -eq 1 ] || return 0
            reconciler_running=0
        }

        cleanup_reconciler_runtime_dir() {
            actions+=" runtime-cleanup"
        }

        run_stopped_netfilter_check() {
            actions+=" verify"
            printf "raw synthetic verifier output\n" >&2
            [ "$verify_result" -eq 0 ]
        }

        daemon_running=1
        reconciler_running=1
        verify_result=0
        actions=""
        stop_service >"$2/stop-result" 2>&1 || exit 68
        [ "$actions" = " stop-reconciler stop-daemon runtime-cleanup verify" ] || exit 69
        [ "$(cat "$2/stop-result")" = "synology-netfilter-stopped: clean" ] || exit 70

        daemon_running=0
        verify_result=1
        actions=""
        stop_service >"$2/stop-result" 2>&1 || exit 71
        [ "$actions" = " stop-reconciler runtime-cleanup verify" ] || exit 72
        [ "$(cat "$2/stop-result")" = "synology-netfilter-stopped: incomplete" ] || exit 73
        printf "stopped-netfilter-report-checks-pass\n"
    ' bash "${DEFINITIONS}" \
    "${TEST_ROOT}" \
    >"${STDOUT_FILE}" \
    2>"${STDERR_FILE}"

STATUS=$?

set -e

if [ "${STATUS}" -ne 0 ]; then
    printf 'ERROR: loading start-stop definitions failed with status %s\n' \
        "${STATUS}" >&2

    sed -n '1,200p' "${STDOUT_FILE}" >&2
    sed -n '1,200p' "${STDERR_FILE}" >&2
    exit 1
fi

if [ -s "${STDERR_FILE}" ]; then
    printf 'ERROR: loading start-stop definitions produced stderr:\n' >&2
    sed -n '1,200p' "${STDERR_FILE}" >&2
    exit 1
fi

EXPECTED="${TEST_ROOT}/expected"

printf '%s\n' \
    payload-verification-pass \
    30 \
    10 \
    1 \
    10 \
    "sudo ${TEST_ROOT}/package/scripts/tailscale-synology-bootstrap install" \
    "${TEST_ROOT}/package/conf/root-control/root-bootstrap.state" \
    "${TEST_ROOT}/run/tailscale-synology" \
    "${TEST_ROOT}/run/tailscale-synology/reconciler.pid" \
    "${TEST_ROOT}/run/tailscale-synology/reconciler.health" \
    "${TEST_ROOT}/run/tailscale-synology/repair.pending" \
    "${TEST_ROOT}/pkgvar/tailscaled.sock" \
    unset \
    identity-checks-pass \
    stability-check-pass \
    orphan-cleanup-pass \
    sigkill-cleanup-pass \
    bootstrap-pending-status-check-pass \
    privileged-status-check-pass \
    runtime-contract-check-pass \
    degraded-status-check-pass \
    repeat-start-checks-pass \
    stopped-netfilter-report-checks-pass \
    >"${EXPECTED}"

if ! cmp -s \
    "${EXPECTED}" \
    "${STDOUT_FILE}"
then
    printf 'ERROR: unexpected package startup defaults\n' >&2

    printf 'Expected:\n' >&2
    sed -n '1,20p' "${EXPECTED}" >&2

    printf 'Actual:\n' >&2
    sed -n '1,20p' "${STDOUT_FILE}" >&2

    exit 1
fi


DAEMON_OUTPUT_MOCK="${TEST_ROOT}/synthetic-daemon-output"
cat >"${DAEMON_OUTPUT_MOCK}" <<'MOCK'
#!/bin/bash
for ((line=1; line<=200; line++)); do
    printf 'synthetic daemon line %s\n' "${line}"
done
printf 'synology-router-close: incomplete\n' >&2
printf 'synology-router-close: incomplete extra detail\n' >&2
printf 'other synthetic daemon output\n'
printf 'synology-router-close: incomplete\n' >&2
MOCK
chmod 0700 "${DAEMON_OUTPUT_MOCK}"

SYNOPKG_DSM_VERSION_MAJOR=7 \
    SYNOPKG_PKGVAR="${TEST_ROOT}/pkgvar" \
    SYNOPKG_PKGDEST="${TEST_ROOT}/pkgdest" \
    bash -c '
        source "$1"
        SERVICE_COMMAND="$2"
        start_daemon
        wait
    ' bash "${DEFINITIONS}" "${DAEMON_OUTPUT_MOCK}"

LIFECYCLE_LOG="${TEST_ROOT}/pkgvar/tailscaled.stdout.log"
if [ "$(wc -l <"${LIFECYCLE_LOG}")" -ne 204 ] ||
    [ "$(tail -n 3 "${LIFECYCLE_LOG}")" != "$(printf '%s\n' \
        '[further tailscaled logs suppressed]' \
        'synology-router-close: incomplete' \
        'synology-router-close: incomplete')" ]; then
    printf 'ERROR: the capped log did not retain only the fixed router Close diagnostic\n' >&2
    tail -n 10 "${LIFECYCLE_LOG}" >&2
    exit 1
fi

printf 'TEST: start-stop definitions load cleanly ... PASS\n'
