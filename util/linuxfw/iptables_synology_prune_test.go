// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

//go:build linux && !ts_omit_iptables

package linuxfw

import (
	"fmt"
	"slices"
	"strings"
	"testing"
)

const synologyPruneWritesWithIPv6NAT = 35

type synologyPruneFixture struct {
	dsmMangleFixture
	cfg        SynologyRuleConfig
	source     synologyStoppedSource
	active     synologyLegacyInventory
	foreign    map[string]string
	wantPrunes []string
	wantWrites int
}

// Model the running configuration described in the r6 research. The IPv4
// filter FORWARD and NAT POSTROUTING parents retain their foreign rows;
// three filter parents and all four mangle parents can become empty.
func newSynologyPruneFixture(t *testing.T, ipv6NAT bool) synologyPruneFixture {
	t.Helper()
	const sharedForward = "-N DEFAULT_FORWARD\n-N DOCKER-USER\n-N DOCKER-FORWARD\n" +
		"-A FORWARD -j DEFAULT_FORWARD\n-A DEFAULT_FORWARD -j DOCKER-USER\n-A DEFAULT_FORWARD -j DOCKER-FORWARD\n" +
		"-A DOCKER-USER -i eth1 -j RETURN\n-A DOCKER-FORWARD -o eth1 -j ACCEPT\n"
	const mangleDelegates = "-N DEFAULT_PREROUTING\n-N DEFAULT_OUTPUT\n" +
		"-A PREROUTING -j DEFAULT_PREROUTING\n-A OUTPUT -j DEFAULT_OUTPUT\n" +
		"-A DEFAULT_PREROUTING " + dsmRestoreMark + "\n-A DEFAULT_OUTPUT " + dsmSaveMark + "\n"

	f, cfg := newDSMOwnedRulesFixture(t)
	f.runner.v6NATAvailable = ipv6NAT
	f.writeFile(t, "iptables.filter", strings.Replace(ownedV4Filter, "-A FORWARD -j ts-forward\n",
		sharedForward+"-A DEFAULT_FORWARD -j ts-forward\n", 1))
	f.writeFile(t, "ip6tables.filter", strings.Replace(ownedV6Filter, "-A INPUT -j ts-input\n-A FORWARD -j ts-forward\n",
		"-N DEFAULT_INPUT\n-N DEFAULT_FORWARD\n-A INPUT -j DEFAULT_INPUT\n-A FORWARD -j DEFAULT_FORWARD\n"+
			"-A DEFAULT_INPUT -j ts-input\n-A DEFAULT_FORWARD -j ts-forward\n", 1))
	f.writeFile(t, "iptables.nat", stopNAT+dsmCleanupOwnedSNAT)
	f.write(t, "iptables", stopMangle+mangleDelegates)
	f.write(t, "ip6tables", stopMangle+mangleDelegates)
	f.writeFile(t, "iptables.raw", stopRaw)
	active := synologyLegacyInventory{
		{"filter": true, "nat": true, "mangle": true, "raw": true},
		{"filter": true, "mangle": true},
	}
	foreign := map[string]string{
		"iptables.filter": synologyFilterPolicies + "-N INPUT_FIREWALL\n-A INPUT -j INPUT_FIREWALL\n" +
			"-A INPUT_FIREWALL -i eth0 -j DROP\n" + sharedForward,
		"ip6tables.filter": synologyFilterPolicies,
		"iptables.nat":     stopNAT,
		"iptables.mangle":  stopMangle,
		"ip6tables.mangle": stopMangle,
		"iptables.raw":     stopRaw,
	}
	if ipv6NAT {
		active[1]["nat"] = true
		f.writeFile(t, "ip6tables.nat", ownedV4NAT)
		foreign["ip6tables.nat"] = "-P PREROUTING ACCEPT\n-P INPUT ACCEPT\n-P OUTPUT ACCEPT\n-P POSTROUTING ACCEPT\n" +
			"-N DOCKER\n-A POSTROUTING -j DOCKER\n"
	}
	wantPrunes := []string{
		"iptables filter DEFAULT_INPUT",
		"ip6tables filter DEFAULT_INPUT",
		"ip6tables filter DEFAULT_FORWARD",
		"iptables mangle DEFAULT_PREROUTING",
		"iptables mangle DEFAULT_OUTPUT",
		"ip6tables mangle DEFAULT_PREROUTING",
		"ip6tables mangle DEFAULT_OUTPUT",
	}
	wantWrites := 32
	if ipv6NAT {
		wantPrunes = slices.Insert(wantPrunes, 3, "ip6tables nat DEFAULT_POSTROUTING")
		wantWrites = synologyPruneWritesWithIPv6NAT
		f.writeFile(t, "ip6tables.nat.mode", "prune-empty-default\n")
	}
	for _, file := range []string{"iptables.filter", "ip6tables.filter", "iptables.nat", "iptables", "ip6tables"} {
		f.writeFile(t, file+".mode", "prune-empty-default\n")
	}
	src, _ := syntheticStopSource(t, f, active)
	return synologyPruneFixture{f, cfg, src, active, foreign, wantPrunes, wantWrites}
}

func (f synologyPruneFixture) checkStopped(t *testing.T) {
	t.Helper()
	for file, expected := range f.foreign {
		if got := f.read(t, file); got != expected {
			t.Errorf("%s changed beyond owned rows and empty delegates:\ngot:\n%s\nwant:\n%s", file, got, expected)
		}
	}
	if err := verifySyntheticStop(f.source, f.active); err != nil {
		t.Fatal(err)
	}
}

func TestSynologyRemovalPrunesEmptyDelegates(t *testing.T) {
	for _, mode := range []string{"daemon", "standalone", "daemon_ipv6_nat", "standalone_ipv6_nat"} {
		t.Run(mode, func(t *testing.T) {
			f := newSynologyPruneFixture(t, strings.HasSuffix(mode, "_ipv6_nat"))
			cleanup := f.source.cleanup
			if strings.HasPrefix(mode, "daemon") {
				if err := f.runner.ReconcileSynologyRules(f.cfg, nil); err != nil {
					t.Fatal(err)
				}
				cleanup = func() error { return f.runner.RemoveSynologyRules(true, true, nil) }
			}
			if err := cleanup(); err != nil {
				t.Fatalf("cleanup with provider pruning: %v", err)
			}
			f.checkStopped(t)
			if got := strings.Split(strings.TrimSpace(f.read(t, "prunes")), "\n"); !slices.Equal(got, f.wantPrunes) {
				t.Errorf("provider pruning = %q, want %q", got, f.wantPrunes)
			}
			writes := f.writes(t)
			if len(writes) != f.wantWrites {
				t.Fatalf("issued %d writes, want %d owned deletions: %q", len(writes), f.wantWrites, writes)
			}
			for _, write := range writes {
				fields := strings.Fields(write)
				if fields[3] != "-D" && (fields[3] != "-X" || !strings.HasPrefix(fields[4], "ts-")) {
					t.Errorf("unexpected cleanup command: %s", write)
				}
			}
			calls := strings.Split(f.read(t, "calls"), "\n")
			for n, call := range calls {
				fields := strings.Fields(call)
				if len(fields) < 4 || fields[3] != "-D" && fields[3] != "-X" {
					continue
				}
				read := strings.Join(fields[:3], " ") + " -S --wait 5"
				if n == 0 || calls[n-1] != read || calls[n+1] != read {
					t.Errorf("write was not bracketed by full table reads: %s", call)
				}
			}
			if err := cleanup(); err != nil || len(f.writes(t)) != f.wantWrites {
				t.Fatalf("already-clean cleanup: %v, writes=%q", err, f.writes(t)[f.wantWrites:])
			}
		})
	}
}

// Test a fresh standalone invocation after a provider exits before or after
// each deletion, including chain deletes and the final mangle deletion.
func TestSynologyPruneInterruptedRecovery(t *testing.T) {
	for _, phase := range []string{"before", "after"} {
		for n := 1; n <= synologyPruneWritesWithIPv6NAT; n++ {
			t.Run(fmt.Sprintf("%s_%02d", phase, n), func(t *testing.T) {
				f := newSynologyPruneFixture(t, true)
				t.Setenv("DSM_MANGLE_FIXTURE_INTERRUPT", fmt.Sprintf("%s-%d", phase, n))
				err := f.source.cleanup()
				if err == nil || !strings.Contains(err.Error(), "provider exit status 1") {
					t.Fatalf("cleanup accepted uncertain provider outcome: %v", err)
				}
				if got := len(f.writes(t)); got != n {
					t.Fatalf("issued %d writes before stopping, want %d", got, n)
				}
				t.Setenv("DSM_MANGLE_FIXTURE_INTERRUPT", "")
				if err := f.source.cleanup(); err != nil {
					t.Fatalf("fresh cleanup could not recover: %v", err)
				}
				f.checkStopped(t)
				expectedWrites := f.wantWrites
				if phase == "before" {
					expectedWrites++ // the interrupted deletion was retried
				}
				if got := len(f.writes(t)); got != expectedWrites {
					t.Errorf("cleanup and recovery issued %d writes, want %d", got, expectedWrites)
				}
			})
		}
	}
}

func TestSynologyPruneRejectsUnrelatedProviderChange(t *testing.T) {
	for _, mode := range []string{"daemon", "standalone"} {
		t.Run(mode, func(t *testing.T) {
			f := newSynologyPruneFixture(t, false)
			f.writeFile(t, "iptables.filter.mode", "prune-empty-default-and-drift\n")
			cleanup := f.source.cleanup
			if mode == "daemon" {
				if err := f.runner.ReconcileSynologyRules(f.cfg, nil); err != nil {
					t.Fatal(err)
				}
				cleanup = func() error { return f.runner.RemoveSynologyRules(true, true, nil) }
			}
			err := cleanup()
			if err == nil || !strings.Contains(err.Error(), "did not produce the expected table") {
				t.Fatalf("cleanup accepted unrelated change during pruning: %v", err)
			}
			if writes := f.writes(t); len(writes) != 1 {
				t.Fatalf("issued further writes after unexpected change: %q", writes)
			}
			if got := f.read(t, "prunes"); got != "iptables filter DEFAULT_INPUT\n" {
				t.Fatalf("provider did not prune the first delegate: %q", got)
			}
			f.writeFile(t, "iptables.filter.mode", "prune-empty-default\n")
			f.foreign["iptables.filter"] += "-A OUTPUT -p tcp -j ACCEPT\n"
			if err := cleanup(); err != nil {
				t.Fatalf("fresh cleanup could not reobserve the changed table: %v", err)
			}
			f.checkStopped(t)
		})
	}
}

func TestSynologyRuleRemovalRequiresExactDelegate(t *testing.T) {
	const keep = synologyFilterPolicies + "-N FOREIGN\n-N ts-input\n" +
		"-A INPUT -p tcp -j FOREIGN\n-A INPUT -p udp -j FOREIGN\n-A FOREIGN -p tcp -j RETURN\n"
	const inbound = "-A INPUT -j DEFAULT_INPUT\n"
	const delegate = "-N DEFAULT_INPUT\n"
	const owned = "-A DEFAULT_INPUT -j ts-input\n"
	const ordinary = keep + delegate + inbound
	const before = ordinary + owned

	for _, tt := range []struct {
		name, before, after string
		ok                  bool
	}{
		{"ordinary deletion", before, ordinary, true},
		{"empty parent prune", before, keep, true},
		{"duplicate owned row", before + owned, before, false},
		{"missing owned row", ordinary, keep, false},
		{"populated delegate", before + "-A DEFAULT_INPUT -p tcp -j RETURN\n", keep, false},
		{"wrong builtin", strings.Replace(before, inbound, "-A FORWARD -j DEFAULT_INPUT\n", 1), keep, false},
		{"conditional reference", strings.Replace(before, inbound, "-A INPUT -i eth0 -j DEFAULT_INPUT\n", 1), keep, false},
		{"goto reference", strings.Replace(before, inbound, "-A INPUT -g DEFAULT_INPUT\n", 1), keep, false},
		{"duplicate reference", before + inbound, keep, false},
		{"other reference", before + "-A FOREIGN -o eth0 --goto DEFAULT_INPUT\n", keep, false},
		{"ambiguous reference", before + "-A OUTPUT -j ACCEPT -j DEFAULT_INPUT\n", keep, false},
		{"additional empty delegate", before + "-N DEFAULT_FORWARD\n-A FORWARD -j DEFAULT_FORWARD\n", keep, false},
		{"policy change", before, strings.Replace(keep, "-P INPUT ACCEPT", "-P INPUT DROP", 1), false},
		{"foreign row reorder", before, strings.Replace(keep,
			"-A INPUT -p tcp -j FOREIGN\n-A INPUT -p udp -j FOREIGN\n",
			"-A INPUT -p udp -j FOREIGN\n-A INPUT -p tcp -j FOREIGN\n", 1), false},
	} {
		t.Run(tt.name, func(t *testing.T) {
			pre, err := decodeSynologyTable("filter", tt.before)
			if err != nil {
				t.Fatal(err)
			}
			post, err := decodeSynologyTable("filter", tt.after)
			if err != nil {
				t.Fatal(err)
			}
			if got := pre.matchesRuleRemoval("DEFAULT_INPUT", []string{"-j", "ts-input"}, post); got != tt.ok {
				t.Errorf("matchesRuleRemoval = %t, want %t", got, tt.ok)
			}
		})
	}
}
