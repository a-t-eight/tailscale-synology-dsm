#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(
    cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &&
        pwd
)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "${TEST_ROOT}"' EXIT

export SYNOPKG_DSM_VERSION_MAJOR=7
export SYNOPKG_PKGDEST="${TEST_ROOT}/package"
export SYNOPKG_PKGVAR="${TEST_ROOT}"
export TAILSCALE_SYNOLOGY_TEST_MODE=1
export TAILSCALE_SYNOLOGY_PROC_ROOT="${TEST_ROOT}/proc"
# shellcheck source=/dev/null
source <(sed '/^case \$1 in/,$d' "${SCRIPT_DIR}/../files/scripts/start-stop-status")

if [ "${PROC_ROOT}" != "${TEST_ROOT}/proc" ] ||
    [ "${LOG_FILE}" != "${TEST_ROOT}/tailscaled.stdout.log" ]; then
    printf 'FAIL: service definitions did not select the isolated fixture paths\n' >&2
    exit 1
fi

FIXTURE="${TEST_ROOT}/fixture"
SETTINGS="${PROC_ROOT}/sys/net"
CASES=0

set_setting() {
    mkdir -p -- "${SETTINGS}/${1%/*}"
    printf '%s\n' "$2" >"${SETTINGS}/$1"
}

set_forwarding_fixture() {
    local family="$1"
    local value="$2"
    local file
    for file in "${SETTINGS}/ipv${family}/conf/"*/forwarding; do
        printf '%s\n' "${value}" >"${file}"
    done
    if [ "${family}" = 4 ]; then
        set_setting ipv4/ip_forward "${value}"
    fi
}

# This is a synthetic topology with the DSM table names and rule order from
# the redacted 5Q-D/E observations. The addresses and selectors are examples.
reset_fixture() {
    rm -rf -- "${PROC_ROOT}" "${FIXTURE}"
    mkdir -p -- "${PROC_ROOT}/net" "${FIXTURE}"
    : >"${FIXTURE}/writes"
    : >"${FIXTURE}/requests"
    : >"${FIXTURE}/table4"
    : >"${FIXTURE}/table6"
    : >"${LOG_FILE}"

    local device
    for device in all default lo ovs_eth0 ovs_eth1 ovs_eth2 eth0 eth1 docker0; do
        set_setting "ipv4/conf/${device}/forwarding" 1
        set_setting "ipv4/conf/${device}/src_valid_mark" 0
        set_setting "ipv6/conf/${device}/forwarding" 1
        set_setting "ipv6/conf/${device}/accept_ra" 0
        set_setting "ipv6/conf/${device}/accept_ra_defrtr" 1
        set_setting "ipv6/conf/${device}/disable_ipv6" 0
    done
    set_setting ipv4/ip_forward 1
    set_setting ipv4/conf/all/src_valid_mark 1
    set_setting ipv6/conf/lo/accept_ra 1
    set_setting ipv6/conf/ovs_eth0/accept_ra 2
    set_setting ipv6/conf/ovs_eth1/accept_ra 2
    set_setting ipv6/conf/ovs_eth2/accept_ra 2

    # Include comments and a hexadecimal alias to exercise the old provider
    # name-file format. Neither family refers to table 52 in the baseline.
    cat >"${FIXTURE}/aliases" <<'ALIASES'
# DSM tables
1 static-table
10 ovs_eth0-table
11 ovs_eth1-table
12 ovs_eth2-table
0x34 overlay # reservation
ALIASES
    cat >"${FIXTURE}/rules4" <<'RULES4'
0:	from all lookup local
2:	from all lookup static-table
11:	from 192.0.2.11 lookup ovs_eth0-table
12:	from 198.51.100.12 lookup ovs_eth1-table
13:	from 203.0.113.13 lookup ovs_eth2-table
32766:	from all lookup main
32767:	from all lookup default
RULES4
    cat >"${FIXTURE}/rules6" <<'RULES6'
0:	from all lookup local
2:	from all lookup static-table
11:	from 2001:db8:11::11 lookup ovs_eth0-table
11:	from fe80::11 lookup ovs_eth0-table
12:	from 2001:db8:12::12 lookup ovs_eth1-table
12:	from fe80::12 lookup ovs_eth1-table
13:	from 2001:db8:13::13 lookup ovs_eth2-table
13:	from fe80::13 lookup ovs_eth2-table
32766:	from all lookup main
RULES6
    cat >"${FIXTURE}/defaults" <<'DEFAULTS'
unicast default via fe80::1 dev ovs_eth0 table main proto boot scope global metric 1024 pref medium
unicast default via fe80::1 dev ovs_eth0 table ovs_eth0-table proto ra scope global metric 1024 cache expires 89sec pref medium
unicast default via fe80::2 dev ovs_eth1 table ovs_eth1-table proto static scope global metric 1024 pref medium
unicast default via fe80::3 dev ovs_eth2 table ovs_eth2-table proto static scope global metric 1024 pref medium
unreachable default dev lo table unspec proto kernel metric 4294967295 error -101 pref medium
DEFAULTS
}

read_routing_table_aliases() {
    cat -- "${FIXTURE}/aliases"
}

ip() {
    local query="$*" fixture
    printf '%s\n' "${query}" >>"${FIXTURE}/requests"
    case "${query}" in
    '-4 -o rule show') fixture=rules4 ;;
    '-6 -o rule show') fixture=rules6 ;;
    '-4 -o route show table 52') fixture=table4 ;;
    '-6 -o route show table 52') fixture=table6 ;;
    '-6 -o -details route show table all exact ::/0') fixture=defaults ;;
    *)
        printf 'unexpected ip invocation %s\n' "${query}" >&2
        return 99
        ;;
    esac
    if [ -s "${FIXTURE}/writes" ] && [ -f "${FIXTURE}/${fixture}.after" ]; then
        fixture+=".after"
    fi
    cat -- "${FIXTURE}/${fixture}"
    if [ -f "${FIXTURE}/${fixture}.stderr" ]; then
        cat -- "${FIXTURE}/${fixture}.stderr" >&2
    fi
    if [ -f "${FIXTURE}/${fixture}.status" ]; then
        return "$(cat -- "${FIXTURE}/${fixture}.status")"
    fi
    return 0
}

sysctl() {
    if [ "$#" -ne 2 ] || [ "$1" != -w ]; then
        printf 'unexpected sysctl invocation %s\n' "$*" >&2
        return 99
    fi
    printf '%s\n' "$2" >>"${FIXTURE}/writes"
    if [ -f "${FIXTURE}/write_failure" ]; then
        return 71
    fi
    if [ ! -f "${FIXTURE}/ineffective_write" ]; then
        case "$2" in
        net.ipv4.ip_forward=1) set_forwarding_fixture 4 1 ;;
        net.ipv6.conf.all.forwarding=1) set_forwarding_fixture 6 1 ;;
        net.ipv4.conf.all.src_valid_mark=1) set_setting ipv4/conf/all/src_valid_mark 1 ;;
        *) return 99 ;;
        esac
    fi
    if [ -f "${FIXTURE}/changed_extra" ]; then
        set_setting ipv4/conf/lo/src_valid_mark 1
    fi
    printf '%s\n' "$2"
}

check_case() {
    local name="$1"
    local expected_status="$2"
    local expected_writes="$3"
    local expected_diagnostic="${4:-}"
    local status=0 writes
    apply_routing_sysctls >"${FIXTURE}/output" 2>&1 || status=$?
    writes="$(cat -- "${FIXTURE}/writes")"
    if [ "${status}" -ne "${expected_status}" ] ||
        [ "${writes}" != "${expected_writes}" ] ||
        { [ -n "${expected_diagnostic}" ] &&
            ! grep -Fq -- "${expected_diagnostic}" "${FIXTURE}/output"; }; then
        printf 'FAIL: %s (status %s, writes [%s])\n' "${name}" "${status}" "${writes}" >&2
        cat -- "${FIXTURE}/output" >&2
        exit 1
    fi
    CASES=$((CASES + 1))
}

reset_fixture
set_setting ipv6/conf/eth0/accept_ra 1
set_setting ipv6/conf/eth1/accept_ra 1
check_case 'DSM earlier priorities and existing per-link RA choices' 0 ''

reset_fixture
set_forwarding_fixture 4 0
check_case 'only IPv4 needs enabling' 0 'net.ipv4.ip_forward=1'

reset_fixture
set_forwarding_fixture 6 0
sed 's/expires 89sec/expires 87sec/' "${FIXTURE}/defaults" >"${FIXTURE}/defaults.after"
check_case 'only IPv6 needs enabling and the RA lifetime counts down' 0 'net.ipv6.conf.all.forwarding=1'

reset_fixture
set_setting ipv4/conf/all/src_valid_mark 0
set_setting ipv4/conf/ovs_eth0/src_valid_mark 1
check_case 'only global source mark validation needs enabling' 0 'net.ipv4.conf.all.src_valid_mark=1'

reset_fixture
set_forwarding_fixture 4 0
set_forwarding_fixture 6 0
set_setting ipv4/conf/all/src_valid_mark 0
check_case 'all required settings can change after preflight' 0 $'net.ipv4.ip_forward=1\nnet.ipv6.conf.all.forwarding=1\nnet.ipv4.conf.all.src_valid_mark=1'

for required in ipv4/ip_forward ipv6/conf/all/forwarding ipv4/conf/all/src_valid_mark; do
    reset_fixture
    set_forwarding_fixture 4 0
    rm -- "${SETTINGS}/${required}"
    check_case "missing ${required}" 1 '' 'cannot read supported routing setting'
done

reset_fixture
set_forwarding_fixture 4 0
set_setting ipv4/conf/all/src_valid_mark 2
check_case 'unsupported global value' 1 '' 'cannot read supported routing setting'

for family in 4 6; do
    reset_fixture
    set_setting "ipv${family}/conf/ovs_eth0/forwarding" 0
    check_case "IPv${family} per-link mismatch" 1 '' 'differs from the global setting'

    reset_fixture
    set_forwarding_fixture "${family}" 0
    set_setting "ipv${family}/conf/default/forwarding" 1
    check_case "IPv${family} new-link default mismatch" 1 '' 'differs from the global setting'

    for priority in 5210 5230 5250 5270; do
        reset_fixture
        set_forwarding_fixture 4 0
        printf '%s:\tfrom all lookup main\n' "${priority}" >>"${FIXTURE}/rules${family}"
        check_case "IPv${family} reserved priority ${priority}" 1 '' "IPv${family} policy rules conflict"

        reset_fixture
        set_forwarding_fixture 4 0
        printf '99:\tfrom all goto %s [unresolved]\n' "${priority}" >>"${FIXTURE}/rules${family}"
        check_case "IPv${family} goto reserved priority ${priority}" 1 '' "IPv${family} policy rules conflict"
    done

    reset_fixture
    printf '99:\tfrom all goto none [unresolved]\n' >>"${FIXTURE}/rules${family}"
    check_case "IPv${family} goto without numeric target" 1 '' "IPv${family} policy rules conflict"

    reset_fixture
    printf '99:\tfrom all goto 32766\n' >>"${FIXTURE}/rules${family}"
    check_case "IPv${family} goto ordinary main-table rule" 0 ''

    reset_fixture
    printf '12:\tfrom all lookup overlay\n' >>"${FIXTURE}/rules${family}"
    check_case "IPv${family} foreign table 52 rule through alias" 1 '' "IPv${family} policy rules conflict"

    reset_fixture
    printf '12:\tfrom all lookup 52\n' >>"${FIXTURE}/rules${family}"
    check_case "IPv${family} foreign table 52 rule through number" 1 '' "IPv${family} policy rules conflict"

    reset_fixture
    printf 'default dev eth0\n' >"${FIXTURE}/table${family}"
    check_case "IPv${family} foreign table 52 route" 1 '' "IPv${family} table 52 is occupied"

    reset_fixture
    printf 'default dev tailscale0\n' >"${FIXTURE}/table${family}"
    check_case "IPv${family} stale tunnel table 52 route" 1 '' "IPv${family} table 52 is occupied"

    reset_fixture
    printf 'Error: ipv%s: FIB table does not exist.\nDump terminated\n' "${family}" >"${FIXTURE}/table${family}.stderr"
    printf '2\n' >"${FIXTURE}/table${family}.status"
    check_case "IPv${family} provider reports absent table" 0 ''

    printf 'default dev eth0\n' >"${FIXTURE}/table${family}"
    check_case "IPv${family} absent-table diagnostic with partial stdout" 1 '' "IPv${family} table 52 is occupied"
done

reset_fixture
printf '5210:\tfrom all fwmark 0x80000/0xff0000 lookup main\n' >>"${FIXTURE}/rules4"
check_case 'matching but stale Tailscale rule holds stopped startup' 1 '' 'IPv4 policy rules conflict'

reset_fixture
printf '14:\tfrom all lookup unmapped-table\n' >>"${FIXTURE}/rules6"
check_case 'ambiguous rule table alias' 1 '' 'IPv6 policy rules conflict'

reset_fixture
printf 'Dump was interrupted and may be inconsistent.\n' >"${FIXTURE}/rules6.stderr"
check_case 'successful ip status with a policy dump diagnostic' 1 '' 'cannot read IPv6 policy rules'

reset_fixture
printf '1\n' >"${FIXTURE}/table6.status"
check_case 'unknown IPv6 table provider failure' 1 '' 'cannot read IPv6 table 52'

reset_fixture
printf 'unexpected output\n' >"${FIXTURE}/defaults"
check_case 'unknown IPv6 route output' 1 '' 'cannot confirm IPv6 native default'

reset_fixture
set_forwarding_fixture 6 0
set_setting ipv6/conf/eth1/accept_ra 1
set_setting ipv6/conf/eth1/accept_ra_defrtr 0
check_case 'IPv6 forwarding would suppress RA on a link without a default' 1 '' 'suppress router advertisements on eth1'

reset_fixture
set_forwarding_fixture 6 0
set_setting ipv6/conf/default/accept_ra 1
check_case 'IPv6 forwarding would suppress RA on new links' 1 '' 'suppress router advertisements on default'

reset_fixture
set_forwarding_fixture 6 0
set_setting ipv6/conf/ovs_eth0/accept_ra_defrtr 0
check_case 'native automatic IPv6 default cannot be renewed' 1 '' 'cannot confirm IPv6 native default'

reset_fixture
set_forwarding_fixture 6 0
set_setting ipv6/conf/ovs_eth0/accept_ra 0
check_case 'ambiguous native IPv6 default requires per-link RA override' 1 '' 'cannot confirm IPv6 native default'

reset_fixture
set_forwarding_fixture 6 0
set_setting ipv6/conf/ovs_eth1/accept_ra 0
set_setting ipv6/conf/eth1/accept_ra 1
set_setting ipv6/conf/eth1/disable_ipv6 1
check_case 'static default and disabled IPv6 link need no active RA' 0 'net.ipv6.conf.all.forwarding=1'

reset_fixture
set_forwarding_fixture 6 0
sed 's/via fe80::1 dev ovs_eth0 table main/via fe80::1 dev ovs_eth1 table main/' \
    "${FIXTURE}/defaults" >"${FIXTURE}/defaults.after"
check_case 'post-write OVS egress change holds without resetting' 1 'net.ipv6.conf.all.forwarding=1' 'native defaults changed'

reset_fixture
set_forwarding_fixture 4 0
: >"${FIXTURE}/changed_extra"
check_case 'post-write per-interface source mark drift holds without resetting' 1 'net.ipv4.ip_forward=1' 'per-interface settings changed'

reset_fixture
set_forwarding_fixture 4 0
sed 's/from 192.0.2.11/from 192.0.2.19/' "${FIXTURE}/rules4" >"${FIXTURE}/rules4.after"
check_case 'post-write earlier policy change holds without resetting' 1 'net.ipv4.ip_forward=1' 'policy rules or per-interface settings changed'

reset_fixture
set_forwarding_fixture 4 0
set_forwarding_fixture 6 0
: >"${FIXTURE}/ineffective_write"
check_case 'ineffective write stops subsequent writes' 1 'net.ipv4.ip_forward=1' 'required routing setting net/ipv4/ip_forward is not enabled'

reset_fixture
set_forwarding_fixture 4 0
set_forwarding_fixture 6 0
: >"${FIXTURE}/write_failure"
check_case 'failed write stops subsequent writes' 1 'net.ipv4.ip_forward=1' 'cannot set net.ipv4.ip_forward'

reset_fixture
set_forwarding_fixture 4 0
rm -r -- "${SETTINGS}/ipv6"
check_case 'genuinely absent IPv6 leaves IPv4 setup available' 0 'net.ipv4.ip_forward=1'
if grep -q '^-6 ' "${FIXTURE}/requests"; then
    printf 'FAIL: read IPv6 routes without an IPv6 stack\n' >&2
    exit 1
fi

reset_fixture
set_forwarding_fixture 4 0
rm -r -- "${SETTINGS}/ipv6"
: >"${PROC_ROOT}/net/if_inet6"
check_case 'missing IPv6 settings with an address inventory' 1 '' 'IPv6 routing configuration is incomplete'

reset_fixture
set_forwarding_fixture 4 0
rm -r -- "${SETTINGS}/ipv6"
printf 'filter\n' >"${PROC_ROOT}/net/ip6_tables_names"
check_case 'missing IPv6 settings with an active firewall inventory' 1 '' 'cannot confirm IPv6 is absent'

reset_fixture
check_routing_policy_before_daemon
printf 'default dev eth0\n' >"${FIXTURE}/table6"
if check_routing_policy_before_daemon >"${FIXTURE}/output" 2>&1 ||
    ! grep -Fq 'IPv6 table 52 is occupied' "${FIXTURE}/output" ||
    [ -s "${FIXTURE}/writes" ]; then
    printf 'FAIL: final read-only policy check accepted a new route conflict\n' >&2
    cat -- "${FIXTURE}/output" >&2
    exit 1
fi
CASES=$((CASES + 1))

printf 'TEST: conditional routing preflight and postchecks (%s cases) ... PASS\n' "${CASES}"
