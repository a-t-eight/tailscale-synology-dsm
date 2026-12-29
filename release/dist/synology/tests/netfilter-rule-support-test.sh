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

PASS_COUNT=0
FAIL_COUNT=0

cleanup() {
    rm -rf -- "${TEST_ROOT}"
}

trap cleanup EXIT

fail() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

assert_nonzero_status() {
    local status="$1"

    if [ "${status}" -eq 0 ]; then
        fail "expected command failure, but it succeeded"
    fi
}

assert_contains() {
    local value="$1"
    local expected="$2"

    case "${value}" in
    *"${expected}"*)
        ;;
    *)
        printf 'ERROR: expected output to contain:\n  %s\n' \
            "${expected}" >&2
        printf 'Actual output:\n%s\n' \
            "${value}" >&2
        exit 1
        ;;
    esac
}

assert_probe_state_clean() {
    if [ -s "${MOCK_CHAINS}" ]; then
        printf 'ERROR: temporary chains remain:\n' >&2
        command cat "${MOCK_CHAINS}" >&2
        exit 1
    fi

    if [ -s "${MOCK_RULES}" ]; then
        printf 'ERROR: temporary rules remain:\n' >&2
        command cat "${MOCK_RULES}" >&2
        exit 1
    fi
}

setup_case() {
    CASE_ROOT="${TEST_ROOT}/case"

    rm -rf -- "${CASE_ROOT}"

    PACKAGE_ROOT="${CASE_ROOT}/package"
    PACKAGE_VAR="${PACKAGE_ROOT}/var"
    PACKAGE_TARGET="${CASE_ROOT}/target"
    MOCK_BIN="${CASE_ROOT}/mock-bin"
    MOCK_IPTABLES="${MOCK_BIN}/iptables"
    MOCK_STATE="${CASE_ROOT}/iptables-state"
    MOCK_COMMANDS="${MOCK_STATE}/commands"
    MOCK_CHAINS="${MOCK_STATE}/chains"
    MOCK_RULES="${MOCK_STATE}/rules"
    DEFINITIONS="${CASE_ROOT}/start-stop-definitions.sh"
    MOCK_PROC="${CASE_ROOT}/proc"

    mkdir -p \
        "${PACKAGE_VAR}" \
        "${PACKAGE_TARGET}/bin" \
        "${MOCK_BIN}" \
        "${MOCK_STATE}" \
        "${MOCK_PROC}/net"

    : >"${MOCK_COMMANDS}"
    : >"${MOCK_CHAINS}"
    : >"${MOCK_RULES}"

    awk '
        /^case \$1 in/ {
            exit
        }

        {
            print
        }
    ' "${START_STOP_SOURCE}" >"${DEFINITIONS}"

    command cat >"${MOCK_IPTABLES}" <<'IPTABLES'
#!/bin/bash

set -u

STATE="${MOCK_IPTABLES_STATE:?}"
COMMANDS="${STATE}/commands"
provider="${0##*/}"
CHAINS="${STATE}/chains"
RULES="${STATE}/rules"
if [ "${provider}" = ip6tables ]; then
    CHAINS+=".v6"
    RULES+=".v6"
fi

printf '%s %s\n' "${provider}" "$*" >>"${COMMANDS}"

if [ "${1:-}" = --version ]; then
    printf '%s v%s (legacy)\n' "${provider}" "${MOCK_IPTABLES_VERSION:-1.8.3}"
    exit 0
fi

# Keep the direct helper fixtures useful before and after the wait is added.
args=("$@")
if [ "$#" -ge 2 ] && [ "${args[$#-2]}" = --wait ]; then
    [ "${args[$#-1]}" = 5 ] || exit 99
    set -- "${args[@]:0:$#-2}"
fi

iptables_error() {
    printf 'iptables: No chain/target/match by that name.\n' >&2
    exit 1
}

contains_line() {
    local value="$1"
    local file="$2"

    grep -Fxq -- "${value}" "${file}" 2>/dev/null
}

add_line() {
    local value="$1"
    local file="$2"

    if ! contains_line "${value}" "${file}"; then
        printf '%s\n' "${value}" >>"${file}"
    fi
}

remove_line() {
    local value="$1"
    local file="$2"
    local temporary="${file}.new.$$"

    contains_line "${value}" "${file}" ||
        return 1

    grep -Fvx -- "${value}" "${file}" \
        >"${temporary}" ||
        true

    mv -f -- "${temporary}" "${file}"
}

remove_rule_prefix() {
    local prefix="$1"
    local temporary="${RULES}.new.$$"

    awk -v prefix="${prefix}" '
        index($0, prefix) != 1 {
            print
        }
    ' "${RULES}" >"${temporary}"

    mv -f -- "${temporary}" "${RULES}"
}

[ "${1:-}" = "-t" ] ||
    iptables_error

table="${2:-}"
shift 2

operation="${1:-}"
shift || true

case "${operation}" in
-S)
    [ "$#" -eq 0 ] && [ ! -e "${STATE}/unreadable" ] || iptables_error
    if [ "${MOCK_IPTABLES_FAIL_LIST:-}" = "${provider}/${table}" ]; then
        iptables_error
    fi
    if [ "${MOCK_IPTABLES_INCOMPLETE_LIST:-}" = "${provider}/${table}" ]; then
        printf '%s\n' '-P INPUT ACCEPT'
        exit 0
    fi
    if [ "${MOCK_IPTABLES_WARN_LIST:-}" = "${provider}/${table}" ]; then
        printf 'iptables: incomplete table output\n' >&2
    fi
    case "${table}" in
    filter) builtins=(INPUT FORWARD OUTPUT) ;;
    mangle) builtins=(PREROUTING INPUT FORWARD OUTPUT POSTROUTING) ;;
    nat) builtins=(PREROUTING INPUT OUTPUT POSTROUTING) ;;
    *) iptables_error ;;
    esac
    printf -- '-P %s ACCEPT\n' "${builtins[@]}"
    if [ "${MOCK_IPTABLES_MALFORMED_LIST:-}" = "${provider}/${table}" ]; then
        printf '%s\n' '-A INPUT malformed'
    fi
    if [ "${table}" = filter ]; then
        printf '%s\n' '-N INPUT_FIREWALL' '-A INPUT_FIREWALL' '-A INPUT_FIREWALL -f'
    fi
    if [ "${MOCK_IPTABLES_FOREIGN_REF:-0}" = 1 ]; then
        awk -F '|' -v table="${table}" '$1 == table { print "-A OUTPUT -g " $2 }' "${CHAINS}"
    fi
    awk -F '|' -v table="${table}" '$1 == table { print "-N " $2 }' "${CHAINS}"
    awk -F '|' -v table="${table}" '
        $1 == table {
            sub(/ESTABLISHED,RELATED/, "RELATED,ESTABLISHED", $3)
            gsub(/0xff0000/, "16711680", $3)
            sub(/--set-mark/, "--set-xmark", $3)
            print "-A " $2 " " $3
        }
    ' "${RULES}"
    ;;
-N)
    chain="${1:-}"
    key="${table}|${chain}"

    [ -n "${chain}" ] && [ "${#chain}" -le 28 ] ||
        iptables_error

    if contains_line "${key}" "${CHAINS}"; then
        iptables_error
    fi

    add_line "${key}" "${CHAINS}"
    case "${MOCK_IPTABLES_NEW_RESULT:-}" in
    collision)
        printf 'iptables: Chain already exists.\n' >&2
        exit 1
        ;;
    failure) exit 1 ;;
    timeout) exit 124 ;;
    foreign)
        add_line "${key}|-j RETURN" "${RULES}"
        exit 124
        ;;
    signal)
        owner="${chain#ts-pf-rule-}"
        if [[ "${owner}" =~ ^[0-9]+-[0-9]+$ ]]; then
            kill -TERM "${owner%%-*}"
        fi
        ;;
    esac
    ;;

-A)
    chain="${1:-}"
    shift || true

    key="${table}|${chain}"
    rule="${key}|$*"

    contains_line "${key}" "${CHAINS}" ||
        iptables_error

    if [ "${MOCK_IPTABLES_FAIL_APPEND:-0}" = "1" ]; then
        iptables_error
    fi
    if [ "${MOCK_IPTABLES_FAIL_CONNMARK:-}" = "${provider}" ] &&
        [[ "$*" == *"-m connmark ! --mark 0x0/0xff0000"* ]]
    then
        iptables_error
    fi

    if [ "${MOCK_IPTABLES_APPEND_NO_PROGRESS:-0}" = 1 ]; then
        exit 0
    fi
    add_line "${rule}" "${RULES}"
    if [ "${MOCK_IPTABLES_FOREIGN_RULE:-0}" = 1 ]; then
        add_line "${key}|-j RETURN" "${RULES}"
    fi
    ;;

-D)
    chain="${1:-}"
    shift || true
    delete_result="${MOCK_IPTABLES_RULE_DELETE_RESULT:-}"
    if [ "${delete_result}" = unchanged ]; then
        exit 124
    fi
    remove_line "${table}|${chain}|$*" "${RULES}" ||
        iptables_error
    case "${delete_result}" in
    timeout) exit 124 ;;
    unreadable)
        : >"${STATE}/unreadable"
        exit 124
        ;;
    foreign)
        add_line "${table}|${chain}|-j RETURN" "${RULES}"
        exit 124
        ;;
    reference)
        add_line "${table}|OUTPUT|-g ${chain}" "${RULES}"
        exit 124
        ;;
    vanished)
        remove_line "${table}|${chain}" "${CHAINS}" ||
            iptables_error
        exit 124
        ;;
    esac
    ;;

-C)
    chain="${1:-}"
    shift || true

    case "${chain}" in
    INPUT|FORWARD|OUTPUT|PREROUTING|POSTROUTING)
        # Reproduce DSM's built-in-chain check failure.
        iptables_error
        ;;
    esac

    key="${table}|${chain}"
    rule="${key}|$*"

    contains_line "${key}" "${CHAINS}" ||
        iptables_error

    if [ "${MOCK_IPTABLES_FAIL_VERIFY:-0}" = "1" ] &&
        [ ! -e "${STATE}/verify-failed" ]
    then
        : >"${STATE}/verify-failed"
        iptables_error
    fi

    if [ "${MOCK_IPTABLES_APPEND_NO_PROGRESS:-0}" = 1 ]; then
        exit 0
    fi
    contains_line "${rule}" "${RULES}" ||
        iptables_error
    ;;

-F)
    chain="${1:-}"
    key="${table}|${chain}"

    contains_line "${key}" "${CHAINS}" ||
        iptables_error

    remove_rule_prefix "${key}|"
    ;;

-X)
    chain="${1:-}"
    key="${table}|${chain}"

    contains_line "${key}" "${CHAINS}" ||
        iptables_error

    if grep -Fq -- "${key}|" "${RULES}"; then
        iptables_error
    fi

    if [ "${MOCK_IPTABLES_DELETE_NO_PROGRESS:-0}" = "1" ]; then
        exit 0
    fi
    remove_line "${key}" "${CHAINS}" ||
        iptables_error
    if [ "${MOCK_IPTABLES_CHAIN_DELETE_TIMEOUT:-0}" = 1 ]; then
        exit 124
    fi
    ;;

*)
    iptables_error
    ;;
esac

exit 0
IPTABLES

    chmod 0755 "${MOCK_IPTABLES}"
    ln -s -- "${MOCK_IPTABLES}" "${PACKAGE_TARGET}/bin/iptables"
    ln -s -- "${MOCK_IPTABLES}" "${PACKAGE_TARGET}/bin/ip6tables"
    : >"${MOCK_CHAINS}.v6"
    : >"${MOCK_RULES}.v6"

    export SYNOPKG_DSM_VERSION_MAJOR=7
    export SYNOPKG_PKGVAR="${PACKAGE_VAR}"
    export SYNOPKG_PKGDEST="${PACKAGE_TARGET}"
    export SYNOPKG_PKGNAME="Tailscale"
    export TAILSCALE_SYNOLOGY_PACKAGE_ROOT="${PACKAGE_ROOT}"

    export MOCK_IPTABLES_STATE="${MOCK_STATE}"
    export MOCK_IPTABLES_FAIL_APPEND=0
    export MOCK_IPTABLES_FAIL_VERIFY=0
    export MOCK_IPTABLES_NEW_RESULT=
    export MOCK_IPTABLES_RULE_DELETE_RESULT=
    export MOCK_IPTABLES_CHAIN_DELETE_TIMEOUT=0
    export MOCK_IPTABLES_FOREIGN_REF=0
    export MOCK_IPTABLES_FOREIGN_RULE=0
    export TAILSCALE_SYNOLOGY_TEST_MODE=1
    export TAILSCALE_SYNOLOGY_PROC_ROOT="${MOCK_PROC}"

    # shellcheck disable=SC1090
    source "${DEFINITIONS}"

    IPTABLES_BIN="${MOCK_IPTABLES}"
}

run_connmark_restore_probe() {
    check_iptables_rule_support \
        "CONNMARK restore target" \
        mangle \
        PREROUTING \
        -m conntrack \
        --ctstate ESTABLISHED,RELATED \
        -m connmark \
        ! --mark 0x0/0xff0000 \
        -j CONNMARK \
        --restore-mark \
        --nfmask 0xff0000 \
        --ctmask 0xff0000
}

test_builtin_failure_temporary_chain_success() {
    setup_case

    if "${IPTABLES_BIN}" \
        -t mangle \
        -C PREROUTING \
        -m conntrack \
        --ctstate ESTABLISHED,RELATED \
        -m connmark \
        ! --mark 0x0/0xff0000 \
        -j CONNMARK \
        --restore-mark \
        --nfmask 0xff0000 \
        --ctmask 0xff0000 \
        >/dev/null 2>&1
    then
        fail "mock unexpectedly accepted built-in PREROUTING check"
    fi

    : >"${MOCK_COMMANDS}"

    run_connmark_restore_probe

    assert_probe_state_clean

    grep -F -- \
        "-t mangle -N ts-pf-rule-" \
        "${MOCK_COMMANDS}" >/dev/null ||
        fail "temporary mangle chain was not created"

    grep -F -- \
        "-t mangle -A ts-pf-rule-" \
        "${MOCK_COMMANDS}" >/dev/null ||
        fail "candidate rule was not appended to the temporary chain"

    grep -F -- \
        "-t mangle -C ts-pf-rule-" \
        "${MOCK_COMMANDS}" >/dev/null ||
        fail "candidate rule was not verified in the temporary chain"

    if grep -Fq -- \
        "-t mangle -C PREROUTING" \
        "${MOCK_COMMANDS}"
    then
        fail "generic probe still checked built-in PREROUTING"
    fi
}

test_append_failure_cleanup() {
    local output
    local status

    setup_case

    export MOCK_IPTABLES_FAIL_APPEND=1

    set +e
    output="$(
        run_connmark_restore_probe 2>&1
    )"
    status=$?
    set -e

    assert_nonzero_status "${status}"

    assert_contains \
        "${output}" \
        "iptables prerequisite CONNMARK restore target for mangle/PREROUTING failed"

    assert_probe_state_clean
}

test_verify_failure_cleanup() {
    local output
    local status

    setup_case

    export MOCK_IPTABLES_FAIL_VERIFY=1

    set +e
    output="$(
        run_connmark_restore_probe 2>&1
    )"
    status=$?
    set -e

    assert_nonzero_status "${status}"

    assert_contains \
        "${output}" \
        "cannot verify iptables prerequisite CONNMARK restore target"

    assert_probe_state_clean
}

enable_ipv6_tables() {
    mkdir -p -- "${MOCK_PROC}/sys/net/ipv6/conf/all"
    printf '0\n' >"${MOCK_PROC}/sys/net/ipv6/conf/all/disable_ipv6"
    printf '%s\n' "$@" >"${MOCK_PROC}/net/ip6_tables_names"
}

run_startup_preflight() {
    # The separate topology suite exercises the existing IPv4 parent probe.
    # shellcheck disable=SC2329
    check_tailscale_nat_topology() {
        printf '%s existing-v4-nat-topology\n' "${IPTABLES_BIN##*/}" >>"${MOCK_COMMANDS}"
    }
    check_netfilter_prerequisites
}

assert_no_probe_creation() {
    if grep -Fq -- ' -N ts-pf-' "${MOCK_COMMANDS}"; then
        fail "rule probe began before required table checks completed"
    fi
}

assert_preflight_rule_parity() {
    local provider="$1"
    local operation
    local guard='-m connmark ! --mark 0x0/0xff0000'
    local mask='--nfmask 0xff0000 --ctmask 0xff0000'

    for operation in A C; do
        grep -Eq -- "^(${provider}) -t mangle -${operation} ts-pf-rule-[0-9]+-[0-9]+ -m conntrack --ctstate ESTABLISHED,RELATED ${guard} -j CONNMARK --restore-mark ${mask} --wait 5$" "${MOCK_COMMANDS}" ||
            fail "${provider} did not issue the daemon's exact CONNMARK restore -${operation}"
        grep -Eq -- "^(${provider}) -t mangle -${operation} ts-pf-rule-[0-9]+-[0-9]+ -m conntrack --ctstate NEW -m mark ! --mark 0x0/0xff0000 -j CONNMARK --save-mark ${mask} --wait 5$" "${MOCK_COMMANDS}" ||
            fail "${provider} did not issue the daemon's exact CONNMARK save -${operation}"
    done
}

test_startup_rule_parity_without_optional_ipv6_nat() {
    setup_case
    # A required mangle table may become available on its first full read.
    enable_ipv6_tables filter

    run_startup_preflight ||
        fail "startup prerequisite check failed"

    assert_preflight_rule_parity iptables
    assert_preflight_rule_parity ip6tables
    if awk '$2 == "-t" && ($(NF - 1) != "--wait" || $NF != 5) { invalid = 1 }
            END { exit !invalid }' "${MOCK_COMMANDS}"
    then
        fail "a table operation omitted the daemon's bounded lock wait"
    fi
    assert_probe_state_clean
    [ ! -s "${MOCK_CHAINS}.v6" ] && [ ! -s "${MOCK_RULES}.v6" ] ||
        fail "IPv6 probe state remains"

    grep -Fxq -- 'iptables existing-v4-nat-topology' "${MOCK_COMMANDS}" ||
        fail "startup lost the IPv4 NAT topology probe"
    if grep -Eq -- '^ip6tables .*nat|^ip6tables .*existing-v4-nat-topology| -(I|C) (PREROUTING|OUTPUT) ' "${MOCK_COMMANDS}"; then
        fail "startup touched optional IPv6 NAT or used a new built-in parent probe"
    fi
}

test_startup_inactive_ipv6_unprobed() {
    setup_case
    enable_ipv6_tables

    run_startup_preflight ||
        fail "startup prerequisite check failed"

    if grep -q '^ip6tables ' "${MOCK_COMMANDS}"; then
        fail "startup contacted the provider for an inactive IPv6 family"
    fi
}

test_startup_disabled_ipv6_unprobed() {
    setup_case
    enable_ipv6_tables filter nat mangle
    printf '1\n' >"${MOCK_PROC}/sys/net/ipv6/conf/all/disable_policy"

    run_startup_preflight ||
        fail "startup prerequisite check failed"

    if grep -q '^ip6tables ' "${MOCK_COMMANDS}"; then
        fail "startup contacted the provider for a disabled IPv6 family"
    fi
}

test_startup_active_ipv6_nat_without_parent_probe() {
    setup_case
    enable_ipv6_tables nat

    run_startup_preflight ||
        fail "startup prerequisite check failed"

    grep -Eq -- '^ip6tables -t nat -A ts-pf-rule-[0-9]+-[0-9]+ -m mark --mark 0xfe0000/0xff0000 -j MASQUERADE --wait 5$' "${MOCK_COMMANDS}" ||
        fail "startup missed rule support for active IPv6 NAT"
    if grep -Eq -- '^ip6tables -t nat -(I|C POSTROUTING) |^ip6tables .*existing-v4-nat-topology' "${MOCK_COMMANDS}"; then
        fail "startup tried a new IPv6 NAT parent probe"
    fi
    if grep -Eq -- '^ip6tables -t (filter|mangle) ' "${MOCK_COMMANDS}"; then
        fail "startup activated an optional IPv6 table for a NAT-only family"
    fi
}

test_startup_rejects_later_family_read_failure_before_writes() {
    local output

    setup_case
    enable_ipv6_tables filter
    export MOCK_IPTABLES_FAIL_LIST=ip6tables/mangle

    if output="$(run_startup_preflight 2>&1)"; then
        fail "startup accepted unreadable required IPv6 mangle"
    fi

    assert_contains "${output}" "ip6tables mangle table"
    assert_no_probe_creation
}

test_startup_rejects_incomplete_or_warned_reads_before_writes() {
    local output

    setup_case
    enable_ipv6_tables filter
    export MOCK_IPTABLES_INCOMPLETE_LIST=ip6tables/filter

    if output="$(run_startup_preflight 2>&1)"; then
        fail "startup accepted an incomplete required IPv6 filter listing"
    fi

    assert_contains "${output}" "ip6tables filter table"
    assert_no_probe_creation

    unset MOCK_IPTABLES_INCOMPLETE_LIST
    export MOCK_IPTABLES_WARN_LIST=ip6tables/filter
    if output="$(run_startup_preflight 2>&1)"; then
        fail "startup accepted a required IPv6 listing with a warning"
    fi

    assert_contains "${output}" "ip6tables filter table"
    assert_no_probe_creation

    unset MOCK_IPTABLES_WARN_LIST
    export MOCK_IPTABLES_MALFORMED_LIST=ip6tables/filter
    if output="$(run_startup_preflight 2>&1)"; then
        fail "startup accepted a malformed append row"
    fi

    assert_contains "${output}" "ip6tables filter table"
    assert_no_probe_creation
}

test_startup_rejects_unbounded_wait_provider_before_writes() {
    local output

    setup_case
    export MOCK_IPTABLES_VERSION=1.4.21

    if output="$(run_startup_preflight 2>&1)"; then
        fail "startup accepted an iptables version with unbounded --wait"
    fi

    assert_contains "${output}" "bounded xtables lock wait"
    assert_no_probe_creation
}

test_startup_rejects_missing_ipv6_connmark_match() {
    local output

    setup_case
    enable_ipv6_tables filter
    export MOCK_IPTABLES_FAIL_CONNMARK=ip6tables

    if output="$(run_startup_preflight 2>&1)"; then
        fail "startup accepted missing IPv6 connmark match support"
    fi

    assert_contains "${output}" "CONNMARK restore target"
    [ ! -s "${MOCK_CHAINS}.v6" ] && [ ! -s "${MOCK_RULES}.v6" ] ||
        fail "IPv6 probe state remains after append failure"
}

test_rule_creation_lost_response() {
    local result
    local status

    for result in failure timeout signal; do
        setup_case
        export MOCK_IPTABLES_NEW_RESULT="${result}"
        status=0

        run_connmark_restore_probe 2>/dev/null || status=$?
        assert_nonzero_status "${status}"
        if [ "${result}" = signal ] && [ "${status}" -ne 143 ]; then
            fail "probe exited with ${status} after TERM during creation"
        fi

        assert_probe_state_clean
        grep -Eq -- ' -X ts-pf-rule-[0-9]+-[0-9]+ --wait 5$' "${MOCK_COMMANDS}" ||
            fail "uncertain creation did not attempt exact empty-chain removal"
        if grep -Eq -- ' -(A|D|F) ' "${MOCK_COMMANDS}"; then
            fail "uncertain creation performed a rule write"
        fi
    done
}

test_rule_creation_existing_chain_untouched() {
    local output

    setup_case

    # shellcheck disable=SC2329
    iptables_preflight_chain_name() {
        printf '%s\n' ts-pf-rule-preexisting
    }
    printf '%s\n' 'mangle|ts-pf-rule-preexisting' >"${MOCK_CHAINS}"
    printf '%s\n' 'mangle|ts-pf-rule-preexisting|-j RETURN' >"${MOCK_RULES}"

    if output="$(run_connmark_restore_probe 2>&1)"; then
        fail "probe reused a preexisting chain"
    fi

    assert_contains "${output}" "already exists"
    if grep -Eq -- ' -(N|A|D|F|X) ' "${MOCK_COMMANDS}"; then
        fail "probe wrote before proving its chain name was unused"
    fi
    grep -Fxq 'mangle|ts-pf-rule-preexisting|-j RETURN' "${MOCK_RULES}" ||
        fail "preexisting chain contents changed"
}

test_rule_creation_preserves_raced_collision() {
    local output

    setup_case
    export MOCK_IPTABLES_NEW_RESULT=collision

    if output="$(run_connmark_restore_probe 2>&1)"; then
        fail "rule probe accepted a chain collision"
    fi

    assert_contains "${output}" "already exists"
    [ -s "${MOCK_CHAINS}" ] || fail "rule probe deleted a chain after explicit EEXIST"
    if grep -Eq -- ' -(A|D|F|X) ' "${MOCK_COMMANDS}"; then
        fail "rule probe wrote to a chain after explicit EEXIST"
    fi
}

test_rule_append_rejects_success_without_progress() {
    local output

    setup_case
    export MOCK_IPTABLES_APPEND_NO_PROGRESS=1

    if output="$(run_connmark_restore_probe 2>&1)"; then
        fail "startup accepted successful append with no private-chain rule"
    fi

    assert_contains "${output}" "cannot confirm one CONNMARK restore target rule"
    assert_probe_state_clean
}

test_rule_cleanup_preserves_foreign_state() {
    local fixture
    local output

    for fixture in uncertain-rule extra-rule external-reference; do
        setup_case
        case "${fixture}" in
        uncertain-rule) export MOCK_IPTABLES_NEW_RESULT=foreign ;;
        extra-rule) export MOCK_IPTABLES_FOREIGN_RULE=1 ;;
        external-reference) export MOCK_IPTABLES_FOREIGN_REF=1 ;;
        esac

        if output="$(run_connmark_restore_probe 2>&1)"; then
            fail "probe accepted ${fixture}"
        fi

        assert_contains "${output}" "cannot remove temporary mangle preflight chain"
        if grep -Eq -- ' -(D|F|X) ' "${MOCK_COMMANDS}"; then
            fail "cleanup mutated drifted probe state with ${fixture}"
        fi
        [ -s "${MOCK_CHAINS}" ] || fail "drifted probe chain disappeared"
    done
}

test_rule_cleanup_confirms_completed_deletes_after_timeout() {
    local output
    local phase

    for phase in rule failure-path chain; do
        setup_case
        case "${phase}" in
        rule) export MOCK_IPTABLES_RULE_DELETE_RESULT=timeout ;;
        failure-path)
            export MOCK_IPTABLES_FAIL_VERIFY=1
            export MOCK_IPTABLES_RULE_DELETE_RESULT=timeout
            ;;
        chain) export MOCK_IPTABLES_CHAIN_DELETE_TIMEOUT=1 ;;
        esac

        if output="$(run_connmark_restore_probe 2>&1)"; then
            fail "probe accepted a timed-out ${phase} deletion"
        fi

        assert_probe_state_clean
        assert_contains "${output}" "returned exit 124"
        assert_contains "${output}" "cannot remove temporary mangle preflight chain"
        if [ "${phase}" = failure-path ]; then
            assert_contains "${output}" "cannot verify iptables prerequisite CONNMARK restore target"
        fi
        [ "$(grep -c -- ' -D ' "${MOCK_COMMANDS}")" -eq 1 ] ||
            fail "cleanup retried the exact rule deletion"
        [ "$(grep -c -- ' -X ' "${MOCK_COMMANDS}")" -eq 1 ] ||
            fail "cleanup retried the exact chain deletion"
        [ "$(tail -n 1 "${MOCK_COMMANDS}")" = 'iptables -t mangle -S --wait 5' ] ||
            fail "cleanup did not read back the final chain deletion"
    done
}

test_rule_cleanup_stops_if_timed_out_delete_cannot_be_confirmed() {
    local result

    for result in unreadable unchanged foreign reference vanished; do
        setup_case
        export MOCK_IPTABLES_RULE_DELETE_RESULT="${result}"

        if run_connmark_restore_probe 2>/dev/null; then
            fail "probe accepted a timed-out deletion with ${result} state"
        fi

        [ "$(tail -n 1 "${MOCK_COMMANDS}")" = 'iptables -t mangle -S --wait 5' ] ||
            fail "cleanup did not read back the timed-out change in ${result} state"
        [ "$(grep -c -- ' -D ' "${MOCK_COMMANDS}")" -eq 1 ] ||
            fail "cleanup retried the rule deletion in ${result} state"
        if grep -Eq -- ' -(F|X) ' "${MOCK_COMMANDS}"; then
            fail "cleanup deleted an unconfirmed chain in ${result} state"
        fi
        case "${result}" in
        foreign) grep -Eq '^mangle\|ts-pf-rule-.+\|-j RETURN$' "${MOCK_RULES}" ||
            fail "cleanup removed the replacement rule" ;;
        reference) grep -Fq 'mangle|OUTPUT|-g ts-pf-rule-' "${MOCK_RULES}" ||
            fail "cleanup removed an external reference" ;;
        esac
    done
}

test_rule_cleanup_rejects_success_without_progress() {
    local output

    setup_case
    export MOCK_IPTABLES_DELETE_NO_PROGRESS=1

    if output="$(run_connmark_restore_probe 2>&1)"; then
        fail "startup trusted successful delete with a residual chain"
    fi

    assert_contains "${output}" "cannot remove temporary mangle preflight chain"
    grep -Fq 'mangle|ts-pf-rule-' "${MOCK_CHAINS}" ||
        fail "mock did not leave the allegedly deleted chain behind"
}

run_case() {
    local name="$1"
    local function_name="$2"

    printf 'TEST: %s ... ' "${name}"

    if (
        set -euo pipefail
        "${function_name}"
    ); then
        printf 'PASS\n'
        PASS_COUNT=$((PASS_COUNT + 1))
    else
        printf 'FAIL\n'
        FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
}

run_case \
    "built-in check fails but temporary-chain probe succeeds" \
    test_builtin_failure_temporary_chain_success

run_case \
    "temporary-chain append failure cleans up" \
    test_append_failure_cleanup

run_case \
    "temporary-chain verification failure cleans up" \
    test_verify_failure_cleanup

run_case "startup exercises both exact CONNMARK rules in each required family" \
    test_startup_rule_parity_without_optional_ipv6_nat
run_case "startup leaves the inactive IPv6 family untouched" \
    test_startup_inactive_ipv6_unprobed
run_case "startup leaves the disabled IPv6 family untouched" \
    test_startup_disabled_ipv6_unprobed
run_case "startup probes active IPv6 NAT without creating a parent jump" \
    test_startup_active_ipv6_nat_without_parent_probe
run_case "startup checks all required families before any write" \
    test_startup_rejects_later_family_read_failure_before_writes
run_case "startup rejects incomplete and warned full-table listings" \
    test_startup_rejects_incomplete_or_warned_reads_before_writes
run_case "startup rejects a provider with unbounded lock wait" \
    test_startup_rejects_unbounded_wait_provider_before_writes
run_case "startup requires lowercase IPv6 connmark match support" \
    test_startup_rejects_missing_ipv6_connmark_match
run_case "guarded rule creation handles failure, timeout and TERM" \
    test_rule_creation_lost_response
run_case "rule creation preserves a preexisting probe name" \
    test_rule_creation_existing_chain_untouched
run_case "rule creation leaves a raced chain collision intact" \
    test_rule_creation_preserves_raced_collision
run_case "rule append rejects successful return without a private-chain rule" \
    test_rule_append_rejects_success_without_progress
run_case "rule cleanup preserves uncertain, foreign and referenced probe state" \
    test_rule_cleanup_preserves_foreign_state
run_case "rule cleanup confirms committed deletions after timeout and reports failure" \
    test_rule_cleanup_confirms_completed_deletes_after_timeout
run_case "rule cleanup stops when a timed-out deletion cannot be confirmed" \
    test_rule_cleanup_stops_if_timed_out_delete_cannot_be_confirmed
run_case "rule cleanup rejects successful deletion with a residual chain" \
    test_rule_cleanup_rejects_success_without_progress

printf '\nResults: %s passed, %s failed\n' \
    "${PASS_COUNT}" \
    "${FAIL_COUNT}"

if [ "${FAIL_COUNT}" -ne 0 ]; then
    exit 1
fi
