// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

//go:build linux && !ts_omit_iptables

package linuxfw

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/coreos/go-iptables/iptables"
	"tailscale.com/version/distro"
)

const (
	dsmManglePolicies = "-P PREROUTING ACCEPT\n-P INPUT ACCEPT\n-P FORWARD DROP\n-P OUTPUT ACCEPT\n-P POSTROUTING ACCEPT\n"
	dsmRestoreMark    = "-m conntrack --ctstate RELATED,ESTABLISHED -m connmark ! --mark 0x0/0xff0000 -j CONNMARK --restore-mark --nfmask 0xff0000 --ctmask 0xff0000"
	dsmSaveMark       = "-m conntrack --ctstate NEW -m mark ! --mark 0x0/0xff0000 -j CONNMARK --save-mark --nfmask 0xff0000 --ctmask 0xff0000"
	dsmForeignMangle  = "-N DOCKER\n-N DSM_POLICY\n-A OUTPUT -j DSM_POLICY\n-A PREROUTING -j DOCKER\n-A DSM_POLICY -j MARK --set-xmark 0x80/0xff\n-A DOCKER -j CONNMARK --save-mark --nfmask 0xff --ctmask 0x7f\n-A DOCKER -m comment --comment \"-j CONNMARK --restore-mark --nfmask 0xffffffff\" -j TCPMSS --clamp-mss-to-pmtu\n-A DOCKER -m comment --comment \"-j\"\n"
)

// Run the real Go iptables provider against an offline command fixture. It
// rejects named reads, checks the selected executable and wait, renders
// canonical state order, and persists each family between subprocesses.
const dsmMangleProviderScript = `#!/bin/sh
set -eu
if [ "$*" = "--version" ]; then
    echo "${0##*/} v1.8.3 (${DSM_MANGLE_FIXTURE_BACKEND:-legacy})"
    exit 0
fi
dir="$DSM_MANGLE_FIXTURE"
family="${0##*/}"
printf '%s %s\n' "$family" "$*" >> "$dir/calls"
[ "$1" = -t ] || exit 1
table="$2"
op="$3"
file="$dir/$family.$table"
modefile="$dir/$family.mode"
mode=
if [ "$table" != mangle ]; then
    modefile="$file.mode"
fi
if [ -f "$modefile" ]; then
    mode=$(/bin/cat "$modefile")
fi
old=$(/bin/cat "$file")
if [ "$op" = -S ]; then
    [ "$*" = "-t $table -S --wait 5" ] || exit 1
    [ "$mode" != read-failure ] || exit 1
    if [ "$mode" = changed-before-write ]; then
        printf '%s\n' '-A FORWARD -p tcp -j ACCEPT' >> "$file"
        /bin/rm "$modefile"
    fi
    if [ -n "$old" ]; then
        printf '%s\n' "$old"
    fi
    exit 0
fi
interrupt=
if [ -n "${DSM_MANGLE_FIXTURE_INTERRUPT:-}" ]; then
    writes=$(/bin/grep -Ec '^[^ ]+ -t [^ ]+ -[ADFINX] ' "$dir/calls")
    interrupt="-$writes"
    if [ "$DSM_MANGLE_FIXTURE_INTERRUPT" = "before$interrupt" ]; then
        exit 1
    fi
fi
chain="$4"
shift 4
if [ "$op" = -I ]; then
    position="$1"
    shift
fi
row="-A $chain"
while [ "$#" -gt 2 ]; do
    arg="$1"
    if [ "$arg" = ESTABLISHED,RELATED ]; then
        arg=RELATED,ESTABLISHED
    fi
    row="$row $arg"
    shift
done
[ "$*" = "--wait 5" ] || exit 1
[ "$mode" != no-progress ] || exit 0
alias_jump=
builtin="$chain"
redirect=false
case "$mode" in
    redirect|redirect-late*) redirect=true ;;
esac
if [ "$op" = -I ] && [ "$redirect" = true ] && [ "$chain" = PREROUTING ]; then
    alias="DEFAULT_$chain"
    old=$(printf '%s\n-N %s\n' "$old" "$alias")
    alias_jump="-A $chain -j $alias"
    row="-A $alias ${row#"-A $chain "}"
    chain="$alias"
    if [ "$mode" != redirect ]; then
        old=$(printf '%s\n%s\n' "$old" "$alias_jump")
        alias_jump=
    fi
elif [ "$op" = -I ] && [ "$mode" = bad-redirect ]; then
    row="-A DOCKER ${row#"-A $chain "}"
    chain=DOCKER
fi
case "$op" in
    -A) printf '%s\n' "$row" >> "$file"; exit 0 ;;
    -N) printf '%s\n' "-N $chain" >> "$file"; exit 0 ;;
    -I|-D|-F|-X) ;;
    *) exit 1 ;;
esac
seen=0
changed=false
{
    while IFS= read -r line; do
        if [ -n "$alias_jump" ]; then
            case "$line" in
                "-A $builtin "*) printf '%s\n' "$alias_jump"; alias_jump= ;;
            esac
        fi
        case "$op" in
            -I)
                case "$line" in
                    "-A $chain "*)
                        seen=$((seen + 1))
                        if [ "$seen" -eq "$position" ]; then
                            printf '%s\n' "$row"
                            changed=true
                        fi
                        ;;
                esac
                ;;
            -D)
                if [ "$line" = "$row" ] && [ "$changed" = false ]; then
                    changed=true
                    continue
                fi
                ;;
            -F)
                case "$line" in
                    "-A $chain "*) continue ;;
                esac
                ;;
            -X)
                if [ "$line" = "-N $chain" ]; then
                    continue
                fi
                ;;
        esac
        printf '%s\n' "$line"
    done <<END_TABLE
$old
END_TABLE
    if [ -n "$alias_jump" ]; then
        printf '%s\n' "$alias_jump"
    fi
    if [ "$op" = -I ] && [ "$changed" = false ]; then
        [ "$position" -eq $((seen + 1)) ] || exit 1
        printf '%s\n' "$row"
    fi
    if [ "$op" = -D ]; then
        [ "$changed" = true ] || exit 1
    fi
    if [ "$mode" = changed-after-write ]; then
        printf '%s\n' '-A FORWARD -p tcp -j ACCEPT'
    fi
} > "$file.new"
case "$mode:$op:$chain" in
    prune-empty-default*:-D:DEFAULT_INPUT|prune-empty-default*:-D:DEFAULT_FORWARD|prune-empty-default*:-D:DEFAULT_POSTROUTING|prune-empty-default*:-D:DEFAULT_PREROUTING|prune-empty-default*:-D:DEFAULT_OUTPUT)
        builtin=${chain#DEFAULT_}
        if ! /bin/grep -q -- "^-A $chain " "$file.new" &&
                [ "$(/bin/grep -Ec -- "^-A .+ (-(j|g)|--jump|--goto) $chain( |$)" "$file.new")" -eq 1 ] &&
                /bin/grep -Fxq -- "-A $builtin -j $chain" "$file.new"; then
            /bin/sed -i "/^-N $chain$/d; /^-A $builtin -j $chain$/d" "$file.new"
            printf '%s %s %s\n' "$family" "$table" "$chain" >> "$dir/prunes"
        fi
        ;;
esac
if [ "$mode" = prune-empty-default-and-drift ]; then
    printf '%s\n' '-A OUTPUT -p tcp -j ACCEPT' >> "$file.new"
fi
/bin/mv "$file.new" "$file"
if [ -n "$interrupt" ] && [ "$DSM_MANGLE_FIXTURE_INTERRUPT" = "after$interrupt" ]; then
    exit 1
fi
case "$mode" in
    failed-after-change|prune-empty-default-and-fail) echo synthetic-private-provider-text >&2; exit 1 ;;
    redirect-late-exit-failure) exit 1 ;;
    redirect-late-read-failure) printf '%s\n' read-failure > "$modefile" ;;
esac
`

type dsmMangleFixture struct {
	dir    string
	runner *iptablesRunner
}

func newDSMMangleFixture(t *testing.T, ipv6 bool) dsmMangleFixture {
	t.Helper()
	dir := t.TempDir()
	t.Setenv("PATH", dir)
	t.Setenv("DSM_MANGLE_FIXTURE", dir)
	fixture := dsmMangleFixture{dir: dir, runner: &iptablesRunner{synology: true, v6FilterAvailable: ipv6}}
	fixture.write(t, "iptables", dsmManglePolicies+dsmForeignMangle)
	fixture.install(t, "iptables")
	var err error
	fixture.runner.ipt4, err = newIPTablesForDistro(iptables.ProtocolIPv4, distro.Synology)
	if err != nil {
		t.Fatal(err)
	}
	if ipv6 {
		fixture.install(t, "ip6tables")
		fixture.write(t, "ip6tables", dsmManglePolicies+dsmForeignMangle)
		fixture.runner.ipt6, err = newIPTablesForDistro(iptables.ProtocolIPv6, distro.Synology)
		if err != nil {
			t.Fatal(err)
		}
	}
	return fixture
}

func (fixture dsmMangleFixture) install(t *testing.T, name string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(fixture.dir, name), []byte(dsmMangleProviderScript), 0755); err != nil {
		t.Fatal(err)
	}
}

func (fixture dsmMangleFixture) writeFile(t *testing.T, name, contents string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(fixture.dir, name), []byte(contents), 0600); err != nil {
		t.Fatal(err)
	}
}

func (fixture dsmMangleFixture) write(t *testing.T, family, contents string) {
	t.Helper()
	fixture.writeFile(t, family+".mangle", contents)
}

func (fixture dsmMangleFixture) read(t *testing.T, name string) string {
	t.Helper()
	out, err := os.ReadFile(filepath.Join(fixture.dir, name))
	if err != nil {
		t.Fatal(err)
	}
	return string(out)
}

func (fixture dsmMangleFixture) writes(t *testing.T) []string {
	t.Helper()
	var writes []string
	for _, call := range strings.Split(fixture.read(t, "calls"), "\n") {
		fields := strings.Fields(call)
		if len(fields) >= 4 && slices.Contains([]string{"-I", "-D", "-A", "-N", "-F", "-X"}, fields[3]) {
			writes = append(writes, call)
		}
	}
	return writes
}

func expectDSMConnmark(t *testing.T, r *iptablesRunner, complete bool) {
	t.Helper()
	if got, err := r.CheckSynologyConnmark(); got != complete || err != nil {
		t.Fatalf("CheckSynologyConnmark() = (%t, %v), want (%t, nil)", got, err, complete)
	}
}

func TestDSMMangleProviderLifecycle(t *testing.T) {
	f := newDSMMangleFixture(t, true)
	foreign := dsmManglePolicies + dsmForeignMangle
	v6Delegates := "-N DEFAULT_PREROUTING\n-N DEFAULT_OUTPUT\n-A PREROUTING -j DEFAULT_PREROUTING\n-A OUTPUT -j DEFAULT_OUTPUT\n"
	v6Original := foreign + v6Delegates
	f.write(t, "ip6tables", v6Original)
	expectDSMConnmark(t, f.runner, false)
	if err := f.runner.AddConnmarkSaveRule(); err != nil {
		t.Fatal(err)
	}
	expectDSMConnmark(t, f.runner, true)
	if err := f.runner.AddConnmarkSaveRule(); err != nil {
		t.Fatal(err)
	}
	if got := len(f.writes(t)); got != 4 {
		t.Fatalf("writes = %d, want four initial inserts", got)
	}
	v6 := f.read(t, "ip6tables.mangle")
	restore6 := "-A DEFAULT_PREROUTING " + dsmRestoreMark + "\n"
	save6 := "-A DEFAULT_OUTPUT " + dsmSaveMark + "\n"
	if !strings.Contains(v6, restore6) || !strings.Contains(v6, save6) {
		t.Fatalf("rules missing from physical delegates:\n%s", v6)
	}
	f.write(t, "ip6tables", strings.Replace(v6, restore6, "", 1))
	expectDSMConnmark(t, f.runner, false)
	if err := f.runner.AddConnmarkSaveRule(); err != nil {
		t.Fatal(err)
	}
	expectDSMConnmark(t, f.runner, true)
	writes := f.writes(t)
	if len(writes) != 5 || !strings.Contains(writes[4], "ip6tables -t mangle -I DEFAULT_PREROUTING 1 ") {
		t.Fatalf("missing rule triggered unexpected writes: %q", writes)
	}
	if err := f.runner.DelConnmarkSaveRule(); err != nil {
		t.Fatal(err)
	}
	if err := f.runner.DelConnmarkSaveRule(); err != nil {
		t.Fatal(err)
	}
	if got := len(f.writes(t)); got != 9 {
		t.Fatalf("writes = %d, want five inserts and exactly four deletes", got)
	}
	if got := f.read(t, "iptables.mangle"); got != foreign {
		t.Errorf("IPv4 foreign rules or policies changed:\n%s", got)
	}
	if got := f.read(t, "ip6tables.mangle"); got != v6Original {
		t.Errorf("IPv6 foreign rules or policies changed:\n%s", got)
	}
}

func TestDSMMangleProviderRenderedMasks(t *testing.T) {
	f := newDSMMangleFixture(t, false)
	alternate := strings.Replace(dsmRestoreMark, "--nfmask 0xff0000 --ctmask 0xff0000", "--ctmask 16711680 --nfmask 0xFF0000", 1)
	alternate = strings.Replace(alternate, "0x0/0xff0000", "0/16711680", 1)
	f.write(t, "iptables", dsmManglePolicies+"-A PREROUTING "+alternate+"\n-A OUTPUT "+dsmSaveMark+"\n")
	expectDSMConnmark(t, f.runner, true)
	if err := f.runner.AddConnmarkSaveRule(); err != nil {
		t.Fatal(err)
	}
	if got := f.writes(t); len(got) != 0 {
		t.Fatalf("equivalent rules triggered writes: %q", got)
	}
	if err := f.runner.DelConnmarkSaveRule(); err != nil {
		t.Fatal(err)
	}
	if got := f.read(t, "iptables.mangle"); got != dsmManglePolicies {
		t.Fatalf("cleanup left %q", got)
	}
}

func TestDSMMangleRejectsConflictsBeforeWriting(t *testing.T) {
	for _, tt := range []struct {
		name string
		add  string
		mode string
	}{
		{name: "unreadable", mode: "read-failure"},
		{name: "incomplete", add: "-A OUTPUT -j"},
		{name: "overlap", add: "-A OUTPUT " + strings.Replace(dsmSaveMark, "--ctmask 0xff0000", "--ctmask 0xffff00", 1) + "\n"},
		{name: "duplicate", add: "-A OUTPUT " + dsmSaveMark + "\n-A OUTPUT " + dsmSaveMark + "\n"},
		{name: "guard", add: "-A OUTPUT " + strings.Replace(dsmSaveMark, "! --mark", "--mark", 1) + "\n"},
		{name: "shift", add: "-A OUTPUT " + dsmSaveMark + " --left-shift-mark 2\n"},
		{name: "revision_zero", add: "-A OUTPUT " + strings.Replace(dsmSaveMark, "--nfmask 0xff0000 --ctmask 0xff0000", "--mask 0xff0000", 1) + "\n"},
		{name: "wrong_direction", add: "-A INPUT " + dsmSaveMark + "\n"},
		{name: "conditional", add: "-N DEFAULT_OUTPUT\n-A OUTPUT -o eth0 -j DEFAULT_OUTPUT\n-A DEFAULT_OUTPUT " + dsmSaveMark + "\n"},
		{name: "shared", add: "-N DEFAULT_OUTPUT\n-A OUTPUT -j DEFAULT_OUTPUT\n-A INPUT -j DEFAULT_OUTPUT\n"},
		{name: "unreachable", add: "-N DEFAULT_OUTPUT\n-A OUTPUT -j DROP\n-A OUTPUT -j DEFAULT_OUTPUT\n-A DEFAULT_OUTPUT " + dsmSaveMark + "\n"},
		{name: "detached", add: "-N DEFAULT_OUTPUT\n"},
		{name: "overlapping_mark", add: "-A INPUT -j MARK --set-xmark 0x10000/0xff\n"},
		{name: "overlapping_tproxy", add: "-A PREROUTING -j TPROXY --on-port 5000 --on-ip 0.0.0.0 --tproxy-mark 0x10000/0xff\n"},
		{name: "overlapping_connmark_save_source", add: "-A OUTPUT -j CONNMARK --save-mark --nfmask 0x10000 --ctmask 0xff\n"},
		{name: "overlapping_connmark_restore_source", add: "-A PREROUTING -j CONNMARK --restore-mark --nfmask 0xff --ctmask 0x10000\n"},
		{name: "wrong_position", add: "-A OUTPUT " + dsmSaveMark + "\n"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			f := newDSMMangleFixture(t, true)
			f.write(t, "iptables", dsmManglePolicies+"-A PREROUTING "+dsmRestoreMark+"\n")
			f.write(t, "ip6tables", dsmManglePolicies+dsmForeignMangle+tt.add)
			if tt.mode != "" {
				f.writeFile(t, "ip6tables.mode", tt.mode)
			}
			if complete, err := f.runner.CheckSynologyConnmark(); complete || err == nil {
				t.Fatalf("CheckSynologyConnmark() = (%t, %v), want observation failure", complete, err)
			}
			if err := f.runner.AddConnmarkSaveRule(); err == nil {
				t.Error("add accepted unknown or conflicting state")
			}
			if err := f.runner.DelConnmarkSaveRule(); err == nil {
				t.Error("delete accepted unknown or conflicting state")
			}
			if writes := f.writes(t); len(writes) != 0 {
				t.Errorf("writes before IPv6 validation: %q", writes)
			}
		})
	}
}

func TestDSMMangleMutationReadback(t *testing.T) {
	for _, tt := range []struct {
		mode      string
		wantWrite int
	}{
		{"redirect", 2},
		{"bad-redirect", 1},
		{"redirect-late", 1},
		{"no-progress", 1},
		{"changed-before-write", 0},
		{"changed-after-write", 1},
	} {
		t.Run(tt.mode, func(t *testing.T) {
			f := newDSMMangleFixture(t, false)
			f.writeFile(t, "iptables.mode", tt.mode)
			if tt.mode == "redirect-late" {
				f.write(t, "iptables", dsmManglePolicies+"-A PREROUTING -p tcp -j ACCEPT\n")
			}
			if err := f.runner.AddConnmarkSaveRule(); (err == nil) != (tt.mode == "redirect") {
				t.Fatalf("AddConnmarkSaveRule() = %v", err)
			}
			if got := f.writes(t); len(got) != tt.wantWrite {
				t.Fatalf("writes = %q, want %d", got, tt.wantWrite)
			}
			if tt.mode == "changed-after-write" {
				// A later reconciliation can repair just the other row
				// after it independently observes the changed table.
				f.writeFile(t, "iptables.mode", "")
				if err := f.runner.AddConnmarkSaveRule(); err != nil {
					t.Fatal(err)
				}
				expectDSMConnmark(t, f.runner, true)
				if got := f.writes(t); len(got) != 2 || !strings.Contains(got[1], " -I OUTPUT ") {
					t.Fatalf("retry did not restrict its repair to OUTPUT: %q", got)
				}
				if got := f.read(t, "iptables.mangle"); !strings.Contains(got, "-A FORWARD -p tcp -j ACCEPT\n") {
					t.Fatal("retry changed the intervening foreign row")
				}
			}
			if tt.mode != "redirect" {
				return
			}
			expectDSMConnmark(t, f.runner, true)
			f.writeFile(t, "iptables.mode", "no-progress")
			if err := f.runner.DelConnmarkSaveRule(); err == nil {
				t.Fatal("reported successful delete without progress")
			}
			if got := f.writes(t); len(got) != 3 || !strings.Contains(got[2], " -D DEFAULT_PREROUTING ") {
				t.Fatalf("did not stop after the failed physical delete: %q", got)
			}
			f.writeFile(t, "iptables.mode", "")
			if err := f.runner.DelConnmarkSaveRule(); err != nil {
				t.Fatal(err)
			}
			expectDSMConnmark(t, f.runner, false)
			if got := f.read(t, "iptables.mangle"); !strings.Contains(got, "-A PREROUTING -j DEFAULT_PREROUTING\n") {
				t.Error("cleanup removed DSM's delegation")
			}
		})
	}
}

func TestDSMMangleStandaloneLoadedFamily(t *testing.T) {
	f := newDSMMangleFixture(t, false)
	f.install(t, "ip6tables")
	f.writeFile(t, "iptables.filter", "-P INPUT ACCEPT\n-P FORWARD ACCEPT\n-P OUTPUT ACCEPT\n")
	f.writeFile(t, "iptables.nat", "-P PREROUTING ACCEPT\n-P INPUT ACCEPT\n-P OUTPUT ACCEPT\n-P POSTROUTING ACCEPT\n")
	f.write(t, "ip6tables", dsmManglePolicies+"-A OUTPUT "+dsmSaveMark+"\n")
	if err := clearSynologyRules(synologyActiveTables{}, synologyActiveTables{mangle: true}, nil); err != nil {
		t.Fatal(err)
	}
	if got := f.read(t, "ip6tables.mangle"); got != dsmManglePolicies {
		t.Fatalf("IPv6 mangle cleanup left %q", got)
	}
	if got := f.read(t, "calls"); strings.Contains(got, "\niptables -t mangle ") || strings.Contains(got, "ip6tables -t filter ") || strings.Contains(got, "ip6tables -t nat ") {
		t.Fatalf("cleanup probed inactive tables:\n%s", got)
	}
	if got := f.writes(t); len(got) != 1 || !slices.Contains(strings.Fields(got[0]), "OUTPUT") {
		t.Fatalf("cleanup issued unexpected writes: %q", got)
	}
}

func TestDSMMangleStandalonePrechecksAllLoadedFamilies(t *testing.T) {
	f := newDSMMangleFixture(t, false)
	f.install(t, "ip6tables")
	activePath := filepath.Join(f.dir, "tables_names")
	f.writeFile(t, "tables_names", "mangle\nraw\n")
	active, err := readSynologyActiveTables(activePath)
	if err != nil || active != (synologyActiveTables{mangle: true}) {
		t.Fatalf("readSynologyActiveTables() = (%+v, %v), want only mangle active", active, err)
	}
	original := dsmManglePolicies + "-A PREROUTING " + dsmRestoreMark + "\n"
	f.write(t, "iptables", original)
	f.writeFile(t, "iptables.filter", dsmCleanupFilter)
	f.writeFile(t, "iptables.nat", dsmCleanupNAT)
	if err := clearSynologyRules(active, active, nil); err == nil || !strings.Contains(err.Error(), "IPv6 mangle") {
		t.Fatalf("cleanup accepted or misdiagnosed unreadable active IPv6 mangle: %v", err)
	}
	if got := f.writes(t); len(got) != 0 {
		t.Fatalf("cleanup wrote before validating the last active family: %q", got)
	}
	if got := f.read(t, "iptables.mangle"); got != original {
		t.Fatalf("unverified cleanup changed IPv4 state: %q", got)
	}
}

func TestDSMMangleReconcileRetainsFailedBuiltinPlacement(t *testing.T) {
	f, cfg := newDSMOwnedRulesFixture(t)
	const earlierRule = "-A PREROUTING -p tcp -j ACCEPT\n"
	const delegate = "-A PREROUTING -j DEFAULT_PREROUTING\n"
	const aliasRestore = "-A DEFAULT_PREROUTING " + dsmRestoreMark + "\n"
	const natSNAT = "-A ts-postrouting -m mark --mark 0x40000/0xff0000 -j MASQUERADE\n"

	// The same delegation in IPv6 existed before the runner tried to
	// install anything. Keep that independent policy order intact.
	v6Mangle := dsmManglePolicies + "-N DEFAULT_PREROUTING\n" + earlierRule + delegate +
		aliasRestore + "-A OUTPUT " + dsmSaveMark + "\n"
	f.write(t, "ip6tables", v6Mangle)
	if err := f.runner.ReconcileSynologyRules(cfg, nil); err != nil {
		t.Fatalf("preexisting policy order: %v", err)
	}
	if writes := f.writes(t); len(writes) != 0 {
		t.Fatalf("healthy preexisting delegation issued writes: %q", writes)
	}

	f.write(t, "iptables", dsmManglePolicies+earlierRule)
	f.writeFile(t, "iptables.mode", "redirect-late")
	if err := f.runner.ReconcileSynologyRules(cfg, nil); err == nil {
		t.Fatal("accepted a newly redirected rule behind a conditional verdict")
	}
	first := f.writes(t)
	if len(first) != 1 || !strings.Contains(first[0], "iptables -t mangle -I PREROUTING 1 ") {
		t.Fatalf("initial failed insertion issued unexpected writes: %q", first)
	}
	f.writeFile(t, "iptables.mode", "")
	displaced := f.read(t, "iptables.mangle")
	if !strings.Contains(displaced, earlierRule) || !strings.Contains(displaced, delegate) ||
		!strings.Contains(displaced, aliasRestore) || strings.Index(displaced, earlierRule) > strings.Index(displaced, delegate) {
		t.Fatalf("fixture did not produce a late delegation:\n%s", displaced)
	}
	f.writeFile(t, "iptables.nat", strings.Replace(ownedV4NAT, natSNAT, "", 1))
	for retry := 0; retry < 3; retry++ {
		if err := f.runner.ReconcileSynologyRules(cfg, nil); err == nil {
			t.Errorf("retry %d adopted the displaced rule", retry+1)
		}
		if writes := f.writes(t); !slices.Equal(writes, first) {
			t.Fatalf("retry %d issued writes while placement was unresolved: %q", retry+1, writes)
		}
	}
	if got := f.read(t, "iptables.mangle"); got != displaced {
		t.Fatal("a failed retry altered the observed mangle table")
	}

	// Simulate a corrected placement while preserving existing policy.
	f.write(t, "iptables", strings.Replace(strings.Replace(displaced, delegate, "", 1), earlierRule, delegate+earlierRule, 1))
	if err := f.runner.ReconcileSynologyRules(cfg, nil); err != nil {
		t.Fatalf("corrected placement: %v", err)
	}
	writes := f.writes(t)
	if len(writes) != 3 || !strings.Contains(writes[1], " -t nat -I ts-postrouting 1 ") ||
		!strings.Contains(writes[2], " -t mangle -I OUTPUT 1 ") {
		t.Fatalf("corrected placement did not repair only the missing rows: %q", writes)
	}
	if err := f.runner.ReconcileSynologyRules(cfg, nil); err != nil {
		t.Fatal(err)
	}
	if got := f.writes(t); !slices.Equal(got, writes) {
		t.Fatalf("healthy retry issued writes: %q", got)
	}
	if got := f.read(t, "ip6tables.mangle"); got != v6Mangle {
		t.Fatal("reconciliation changed a valid preexisting delegation")
	}
}

func TestDSMMangleReconcilePendingPlacementSurvivesUncertainOutcome(t *testing.T) {
	for _, tc := range []struct {
		mode, reason string
	}{
		{"redirect-late-exit-failure", "provider exit status 1"},
		{"redirect-late-read-failure", "listing DSM IPv4 mangle table"},
	} {
		t.Run(tc.mode, func(t *testing.T) {
			f, cfg := newDSMOwnedRulesFixture(t)
			const earlierRule = "-A PREROUTING -p tcp -j ACCEPT\n"
			const aliasRestore = "-A DEFAULT_PREROUTING " + dsmRestoreMark + "\n"
			base := dsmManglePolicies + earlierRule
			if err := f.runner.ReconcileSynologyRules(cfg, nil); err != nil {
				t.Fatal(err)
			}
			f.write(t, "iptables", base)
			f.writeFile(t, "iptables.mode", tc.mode)
			if err := f.runner.ReconcileSynologyRules(cfg, nil); err == nil || !strings.Contains(err.Error(), tc.reason) {
				t.Fatalf("uncertain insertion outcome: %v", err)
			}
			f.writeFile(t, "iptables.mode", "")
			displaced := f.read(t, "iptables.mangle")
			if !strings.Contains(displaced, aliasRestore) {
				t.Fatal("the provider did not mutate before simulating failure")
			}
			writes := f.writes(t)
			if len(writes) != 1 {
				t.Fatalf("unknown outcome issued extra writes: %q", writes)
			}
			if complete, err := f.runner.CheckSynologyConnmark(); complete || err == nil {
				t.Fatalf("CheckSynologyConnmark = (%t, %v) after uncertain placement", complete, err)
			}
			for _, apply := range []func() error{
				f.runner.AddConnmarkSaveRule,
				func() error { return f.runner.ReconcileSynologyRules(cfg, nil) },
			} {
				if err := apply(); err == nil || !strings.Contains(err.Error(), "first position") {
					t.Fatalf("retry ignored unresolved placement: %v", err)
				}
			}
			if got := f.writes(t); !slices.Equal(got, writes) {
				t.Fatalf("uncertain placement authorized extra writes: %q", got)
			}

			if err := f.runner.RemoveSynologyRules(true, true, nil); err != nil {
				t.Fatalf("verified cleanup could not delete a managed row at its physical parent: %v", err)
			}
			if got, want := f.read(t, "iptables.mangle"), strings.Replace(displaced, aliasRestore, "", 1); got != want {
				t.Fatalf("cleanup changed policy or the physical delegation:\n%s", got)
			}
			writes = f.writes(t)
			if err := f.runner.RemoveSynologyRules(true, true, nil); err != nil {
				t.Fatalf("repeated verified cleanup: %v", err)
			}
			if err := f.runner.ReconcileSynologyRules(cfg, nil); err == nil {
				t.Fatal("cleanup inadvertently authorized reuse of the displaced empty delegate")
			}
			if got := f.writes(t); !slices.Equal(got, writes) {
				t.Fatalf("clean repeat or blocked replay issued writes from an empty delegate: %q", got)
			}
			// Once the faulty delegate is removed, a new cycle may restore
			// the mark at the originally requested builtin position.
			f.write(t, "iptables", base)
			if err := f.runner.ReconcileSynologyRules(cfg, nil); err != nil {
				t.Fatalf("reconcile after delegate removal: %v", err)
			}
			mangle := f.read(t, "iptables.mangle")
			firstRow := "-A PREROUTING " + dsmRestoreMark + "\n"
			first, policy := strings.Index(mangle, firstRow), strings.Index(mangle, earlierRule)
			if first < 0 || policy < 0 || first > policy || strings.Contains(mangle, "DEFAULT_PREROUTING") {
				t.Fatalf("recovery did not restore the requested builtin ordering:\n%s", mangle)
			}
			writes = f.writes(t)
			if err := f.runner.ReconcileSynologyRules(cfg, nil); err != nil || !slices.Equal(f.writes(t), writes) {
				t.Fatalf("reconcile after verified recovery = %v, writes = %q", err, f.writes(t))
			}
		})
	}
}
