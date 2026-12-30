// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

//go:build linux && !ts_omit_iptables

package linuxfw

import (
	"errors"
	"net/netip"
	"slices"
	"strings"
	"testing"
)

const (
	ownedV4PortRule = "-A ts-input -p udp -m udp --dport 41641 -j ACCEPT\n"
	ownedV4Filter   = synologyFilterPolicies +
		"-N DEFAULT_INPUT\n-N INPUT_FIREWALL\n-N ts-input\n-N ts-forward\n" +
		"-A INPUT -j INPUT_FIREWALL\n-A INPUT -j DEFAULT_INPUT\n" +
		"-A DEFAULT_INPUT -j ts-input\n-A INPUT_FIREWALL -i eth0 -j DROP\n" +
		"-A FORWARD -j ts-forward\n" +
		"-A ts-input -s 100.101.102.104/32 -i lo -j ACCEPT\n" +
		"-A ts-input -i tailscale0 -j ACCEPT\n" +
		"-A ts-input -s 100.115.92.0/23 ! -i tailscale0 -j RETURN\n" +
		"-A ts-input -s 100.64.0.0/10 ! -i tailscale0 -j DROP\n" +
		ownedV4PortRule +
		"-A ts-forward -i tailscale0 -j MARK --set-xmark 0x40000/0xff0000\n" +
		"-A ts-forward -m mark --mark 0x40000/0xff0000 -j ACCEPT\n" +
		"-A ts-forward -s 100.64.0.0/10 -o tailscale0 -j DROP\n" +
		"-A ts-forward -o tailscale0 -m conntrack ! --ctstate RELATED,ESTABLISHED -j DROP\n" +
		"-A ts-forward -o tailscale0 -j ACCEPT\n"
	ownedV6Filter = synologyFilterPolicies +
		"-N ts-input\n-N ts-forward\n-A INPUT -j ts-input\n-A FORWARD -j ts-forward\n" +
		"-A ts-input -s fd7a:115c:a1e0::12/128 -i lo -j ACCEPT\n" +
		"-A ts-input -i tailscale0 -j ACCEPT\n" +
		"-A ts-input -p udp -m udp --dport 41642 -j ACCEPT\n" +
		"-A ts-forward -i tailscale0 -j MARK --set-xmark 0x40000/0xff0000\n" +
		"-A ts-forward -m mark --mark 0x40000/0xff0000 -j ACCEPT\n" +
		"-A ts-forward -o tailscale0 -m conntrack ! --ctstate RELATED,ESTABLISHED -j DROP\n" +
		"-A ts-forward -o tailscale0 -j ACCEPT\n"
	ownedV4NAT = "-P PREROUTING ACCEPT\n-P INPUT ACCEPT\n-P OUTPUT ACCEPT\n-P POSTROUTING ACCEPT\n" +
		"-N DEFAULT_POSTROUTING\n-N DOCKER\n-N ts-postrouting\n" +
		"-A POSTROUTING -j DOCKER\n-A POSTROUTING -j DEFAULT_POSTROUTING\n" +
		"-A DEFAULT_POSTROUTING -j ts-postrouting\n" +
		"-A ts-postrouting -m mark --mark 0x40000/0xff0000 -j MASQUERADE\n"
	ownedMangle = dsmManglePolicies +
		"-A PREROUTING " + dsmRestoreMark + "\n-A OUTPUT " + dsmSaveMark + "\n" + dsmForeignMangle
)

func newDSMOwnedRulesFixture(t *testing.T) (dsmMangleFixture, SynologyRuleConfig) {
	t.Helper()
	f := newDSMMangleFixture(t, true)
	f.runner.v6Available = true
	for file, contents := range map[string]string{
		"iptables.filter":  ownedV4Filter,
		"iptables.nat":     ownedV4NAT,
		"iptables.mangle":  ownedMangle,
		"ip6tables.filter": ownedV6Filter,
		"ip6tables.mangle": ownedMangle,
	} {
		f.writeFile(t, file, contents)
	}
	return f, SynologyRuleConfig{
		Tunnel: "tailscale0", CGNAT: CGNATModeDrop, SNAT: true, Stateful: true,
		LocalAddrs: []netip.Addr{netip.MustParseAddr("100.101.102.104"), netip.MustParseAddr("fd7a:115c:a1e0::12")},
		PortV4:     41641, PortV6: 41642,
	}
}

func dsmOwnedWrites(t *testing.T, f dsmMangleFixture) []string {
	t.Helper()
	return slices.DeleteFunc(strings.Split(strings.TrimSpace(f.read(t, "calls")), "\n"), func(call string) bool {
		return strings.Contains(call, " -S ")
	})
}

func TestDSMOwnedRuleTargetedRepairs(t *testing.T) {
	for _, tc := range []struct {
		name, file, row, rendered string
	}{
		{"mark", "iptables.filter", "-A ts-forward -i tailscale0 -j MARK --set-xmark 0x40000/0xff0000", "-A ts-forward -i tailscale0 -j MARK --set-mark 0x40000/0xff0000"},
		{"stateful", "iptables.filter", "-A ts-forward -o tailscale0 -m conntrack ! --ctstate RELATED,ESTABLISHED -j DROP", ""},
		{"snat", "iptables.nat", "-A ts-postrouting -m mark --mark 0x40000/0xff0000 -j MASQUERADE", ""},
		{"udp", "iptables.filter", "-A ts-input -p udp -m udp --dport 41641 -j ACCEPT", "-A ts-input -p udp --dport 41641 -j ACCEPT"},
		{"loopback", "iptables.filter", "-A ts-input -s 100.101.102.104/32 -i lo -j ACCEPT", "-A ts-input -i lo -s 100.101.102.104 -j ACCEPT"},
		{"cgnat", "iptables.filter", "-A ts-input -s 100.64.0.0/10 ! -i tailscale0 -j DROP", "-A ts-input ! -i tailscale0 -s 100.64.0.0/10 -j DROP"},
		{"ipv4-save", "iptables.mangle", "-A OUTPUT " + dsmSaveMark, ""},
		{"ipv4-restore", "iptables.mangle", "-A PREROUTING " + dsmRestoreMark, ""},
		{"ipv6-save", "ip6tables.mangle", "-A OUTPUT " + dsmSaveMark, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f, cfg := newDSMOwnedRulesFixture(t)
			if err := f.runner.ReconcileSynologyRules(cfg, nil); err != nil {
				t.Fatal(err)
			}
			if writes := dsmOwnedWrites(t, f); len(writes) != 0 {
				t.Fatalf("healthy reconciliation issued writes: %q", writes)
			}
			before := make(map[string]string)
			for _, file := range []string{"iptables.filter", "iptables.nat", "iptables.mangle", "ip6tables.filter", "ip6tables.mangle"} {
				before[file] = f.read(t, file)
			}
			if !strings.Contains(before[tc.file], tc.row+"\n") {
				t.Fatalf("fixture missing %s", tc.row)
			}
			f.writeFile(t, tc.file, strings.Replace(before[tc.file], tc.row+"\n", "", 1))
			if err := f.runner.ReconcileSynologyRules(cfg, nil); err != nil {
				t.Fatal(err)
			}
			if err := f.runner.ReconcileSynologyRules(cfg, nil); err != nil {
				t.Fatal(err)
			}
			if writes := dsmOwnedWrites(t, f); len(writes) != 1 || !strings.Contains(writes[0], " -I ") {
				t.Fatalf("expected exactly one insert through repair and verification, got %q", writes)
			}
			if tc.rendered != "" {
				before[tc.file] = strings.Replace(before[tc.file], tc.row, tc.rendered, 1)
			}
			for file, want := range before {
				got := f.read(t, file)
				if strings.HasSuffix(file, ".mangle") && file == tc.file {
					// A mangle insertion keeps an established place before the
					// DSM/DOCKER policy. The fixture old row was appended.
					if got = strings.Replace(got, tc.row+"\n", "", 1); strings.Count(f.read(t, file), tc.row+"\n") != 1 {
						t.Fatalf("%s did not regain exactly one %q", file, tc.row)
					}
					want = strings.Replace(want, tc.row+"\n", "", 1)
				}
				if got != want {
					if file == tc.file && !strings.HasSuffix(file, ".mangle") {
						// New rows that append can appear at the end of the
						// listing. Compare in-chain order and all declarations.
						_, table, _ := strings.Cut(file, ".")
						have, err1 := decodeSynologyTable(table, got)
						wanted, err2 := decodeSynologyTable(table, want)
						if err1 == nil && err2 == nil && have.equal(wanted) {
							continue
						}
					}
					t.Errorf("repair unexpectedly changed %s", file)
				}
			}
		})
	}
}

func TestDSMOwnedRuleRejectsAmbiguityBeforeWrites(t *testing.T) {
	const cgnat = "-A ts-input -s 100.64.0.0/10 ! -i tailscale0 -j DROP\n"
	const exception = "-A ts-input -s 100.115.92.0/23 ! -i tailscale0 -j RETURN\n"
	const udp = "-A ts-input -p udp -m udp --dport 41641 -j ACCEPT\n"
	for _, tc := range []struct{ name, file, old, new string }{
		{"unexpected_port", "iptables.filter", udp, strings.Replace(udp, "41641", "41643", 1)},
		{"wrong_cgnat_policy", "iptables.filter", exception + cgnat, strings.Replace(cgnat, "-j DROP", "-j RETURN", 1)},
		{"duplicate", "iptables.filter", udp, udp + udp},
		{"wrong_order", "iptables.filter", exception + cgnat + udp, udp + exception + cgnat},
		{"unknown_child_content", "ip6tables.filter", "-A INPUT -j ts-input\n", "-A INPUT -j ts-input\n-A ts-forward -j DROP\n"},
		{"missing_active_policy", "ip6tables.filter", "-P INPUT ACCEPT\n", ""},
		{"mangle_overlap", "ip6tables.mangle", "-A OUTPUT " + dsmSaveMark + "\n", "-A OUTPUT " + dsmSaveMark + "\n-A OUTPUT " + strings.Replace(dsmSaveMark, "--ctmask 0xff0000", "--ctmask 0xffff00", 1) + "\n"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f, cfg := newDSMOwnedRulesFixture(t)
			if err := f.runner.ReconcileSynologyRules(cfg, nil); err != nil {
				t.Fatal(err)
			}
			original := f.read(t, tc.file)
			changed := strings.Replace(original, tc.old, tc.new, 1)
			if changed == original {
				t.Fatal("fixture did not change")
			}
			f.writeFile(t, tc.file, changed)
			// A missing early IPv4 NAT row is repairable in isolation.
			f.writeFile(t, "iptables.nat", strings.Replace(ownedV4NAT, "-A ts-postrouting -m mark --mark 0x40000/0xff0000 -j MASQUERADE\n", "", 1))
			if err := f.runner.ReconcileSynologyRules(cfg, nil); err == nil {
				t.Fatal("accepted ambiguous or incomplete state")
			}
			if writes := dsmOwnedWrites(t, f); len(writes) != 0 {
				t.Fatalf("ambiguous state triggered writes: %q", writes)
			}
		})
	}
}

func TestDSMOwnedRuleHookLossAndCleanup(t *testing.T) {
	f, cfg := newDSMOwnedRulesFixture(t)
	if err := f.runner.ReconcileSynologyRules(cfg, nil); err != nil {
		t.Fatal(err)
	}
	natLost := strings.Replace(ownedV4NAT, "-A DEFAULT_POSTROUTING -j ts-postrouting\n", "", 1)
	f.writeFile(t, "iptables.nat", natLost)
	if err := f.runner.ReconcileSynologyRules(cfg, nil); err != nil {
		t.Fatal(err)
	}
	writes := dsmOwnedWrites(t, f)
	if len(writes) != 3 {
		t.Fatalf("an unhooked populated NAT child needs three writes, got %q", writes)
	}
	for n, fragment := range []string{"-D ts-postrouting -m mark", "-I DEFAULT_POSTROUTING 1 -j ts-postrouting", "-I ts-postrouting 1"} {
		if !strings.Contains(writes[n], "-t nat "+fragment) {
			t.Errorf("write %d = %q, want nat %s", n, writes[n], fragment)
		}
	}
	if err := f.runner.RemoveSynologyRules(true, true, nil); err != nil {
		t.Fatal(err)
	}
	writesAfterCleanup := len(dsmOwnedWrites(t, f))
	if err := f.runner.RemoveSynologyRules(true, true, nil); err != nil {
		t.Fatal(err)
	}
	if len(dsmOwnedWrites(t, f)) != writesAfterCleanup {
		t.Fatal("a second removal issued writes")
	}
	for _, file := range []string{"iptables.filter", "iptables.nat", "ip6tables.filter"} {
		if contents := f.read(t, file); strings.Contains(contents, "ts-") {
			t.Fatalf("retained an owned chain or hook in %s", file)
		}
	}
	if got := f.read(t, "iptables.mangle"); got != dsmManglePolicies+dsmForeignMangle {
		t.Fatal("cleanup changed unowned mangle rules")
	}
}

type dsmFaultyRuleProvider struct {
	*iptablesProvider
	onInsert func() error
	onRead   func() error
}

func (p dsmFaultyRuleProvider) listTable(table string) (string, error) {
	if table == "filter" && p.onRead != nil {
		if err := p.onRead(); err != nil {
			return "", err
		}
	}
	return p.iptablesProvider.listTable(table)
}

func (p dsmFaultyRuleProvider) Insert(table, chain string, pos int, args ...string) error {
	if table == "filter" && p.onInsert != nil {
		return p.onInsert()
	}
	return p.iptablesProvider.Insert(table, chain, pos, args...)
}

func TestDSMOwnedRulesReplansAfterLateForeignRules(t *testing.T) {
	const (
		forwardHook = "-A FORWARD -j ts-forward\n"
		natHook     = "-A DEFAULT_POSTROUTING -j ts-postrouting\n"
	)
	withDocker := func(filter string) string {
		filter = strings.Replace(filter, "-N ts-input\n", "-N DOCKER-USER\n-N DOCKER-FORWARD\n-N ts-input\n", 1)
		return strings.Replace(filter, forwardHook, "-A FORWARD -j DOCKER-USER\n-A FORWARD -j DOCKER-FORWARD\n"+forwardHook, 1)
	}
	nat := strings.Replace(ownedV4NAT, "-N ts-postrouting\n", "-N LIBVIRT_PRT\n-N ts-postrouting\n", 1)
	nat = strings.Replace(nat, natHook, "-A DEFAULT_POSTROUTING -j LIBVIRT_PRT\n"+
		"-A DEFAULT_POSTROUTING -s 192.168.122.0/24 ! -d 192.168.122.0/24 -p tcp -j MASQUERADE\n"+
		"-A DEFAULT_POSTROUTING -s 192.168.122.0/24 ! -d 192.168.122.0/24 -p udp -j MASQUERADE\n"+natHook, 1)
	for _, tc := range []struct {
		name      string
		driftRead int
	}{
		{"before_first_write", 2},
		{"after_verified_write", 4},
	} {
		t.Run(tc.name, func(t *testing.T) {
			// The reads are initial scan, pre-write guard, immediate
			// readback, and final table recheck.
			f, cfg := newDSMPartialRuleFixture(t)
			reads := 0
			f.runner.ipt4 = &dsmFaultyRuleProvider{
				iptablesProvider: f.runner.ipt4.(*iptablesProvider),
				onRead: func() error {
					reads++
					if reads == tc.driftRead {
						f.writeFile(t, "iptables.filter", withDocker(f.read(t, "iptables.filter")))
						f.writeFile(t, "iptables.nat", nat)
					}
					return nil
				},
			}
			if err := f.runner.ReconcileSynologyRules(cfg, nil); err != nil {
				t.Fatalf("repair after late startup updates: %v", err)
			}
			if err := f.runner.ReconcileSynologyRules(cfg, nil); err != nil {
				t.Fatalf("recheck after repair: %v", err)
			}
			writes := dsmOwnedWrites(t, f)
			if len(writes) != 1 || !strings.Contains(writes[0], " -t filter -I ts-input 5 -p udp --dport 41641 ") {
				t.Fatalf("expected one owned port rule insertion, got %q", writes)
			}

			// The late Docker and Libvirt rules precede the existing hooks.
			// Compare all declarations and the exact per-chain ordering.
			filter := withDocker(strings.Replace(ownedV4Filter, ownedV4PortRule, "-A ts-input -p udp --dport 41641 -j ACCEPT\n", 1))
			for _, want := range []struct{ table, listing string }{{"filter", filter}, {"nat", nat}} {
				before, err := decodeSynologyTable(want.table, want.listing)
				if err != nil {
					t.Fatal(err)
				}
				after, err := decodeSynologyTable(want.table, f.read(t, "iptables."+want.table))
				if err != nil {
					t.Fatal(err)
				}
				if !before.equal(after) {
					t.Errorf("%s table differs from the expected post-startup rule order", want.table)
				}
			}
		})
	}
}

func newDSMPartialRuleFixture(t *testing.T) (dsmMangleFixture, SynologyRuleConfig) {
	t.Helper()
	f, cfg := newDSMOwnedRulesFixture(t)
	f.writeFile(t, "iptables.filter", strings.Replace(ownedV4Filter, ownedV4PortRule, "", 1))
	return f, cfg
}

func TestDSMOwnedRulesBoundSnapshotReplans(t *testing.T) {
	for _, tc := range []struct {
		name                             string
		driftRead, wantReads, wantWrites int
	}{
		{"before_first_write", 2, 6, 0},
		{"after_verified_write", 4, 8, 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f, cfg := newDSMPartialRuleFixture(t)
			const foreign = "-A OUTPUT -p tcp -j ACCEPT\n"
			reads := 0
			f.runner.ipt4 = &dsmFaultyRuleProvider{
				iptablesProvider: f.runner.ipt4.(*iptablesProvider),
				onRead: func() error {
					reads++
					if reads >= tc.driftRead && reads%2 == 0 {
						current := f.read(t, "iptables.filter")
						if strings.Contains(current, foreign) {
							current = strings.Replace(current, foreign, "", 1)
						} else {
							current += foreign
						}
						f.writeFile(t, "iptables.filter", current)
					}
					return nil
				},
			}
			err := f.runner.ReconcileSynologyRules(cfg, nil)
			if err == nil || !strings.Contains(err.Error(), "DSM IPv4 filter changed during reconciliation") {
				t.Fatalf("persistent drift = %v", err)
			}
			if reads != tc.wantReads {
				t.Errorf("persistent drift used %d IPv4 filter reads, want %d", reads, tc.wantReads)
			}
			if writes := dsmOwnedWrites(t, f); len(writes) != tc.wantWrites {
				t.Errorf("persistent drift issued %d writes, want %d: %q", len(writes), tc.wantWrites, writes)
			}
		})
	}
}

func TestDSMOwnedRulesRefuseUnsafeReplans(t *testing.T) {
	readFailure := errors.New("mock filter read failure")
	const foreign = "-A OUTPUT -p tcp -j ACCEPT\n"
	for _, tc := range []struct {
		name                  string
		driftRead, wantWrites int
		change                func(string) string
		message               string
	}{
		{
			"foreign_reference", 2, 0,
			func(s string) string { return s + "-A INPUT_FIREWALL -p udp -j ts-forward\n" },
			"DSM IPv4 filter changed during reconciliation",
		},
		{
			"unknown_row_after_verified_write", 4, 1,
			func(s string) string { return s + "-A ts-forward -j DROP\n" },
			"DSM IPv4 filter changed during reconciliation",
		},
		{
			"ambiguous_hook", 2, 0,
			func(s string) string { return s + "-A FORWARD -j ts-forward\n" },
			"duplicate DSM hooks",
		},
		{
			"malformed_table", 2, 0,
			func(s string) string { return strings.Replace(s, "-P INPUT ACCEPT\n", "", 1) },
			"rule in undeclared chain INPUT",
		},
		{
			"unreachable_hook", 2, 0,
			func(s string) string {
				return strings.Replace(s, "-A FORWARD -j ts-forward\n", "-A FORWARD -j DROP\n-A FORWARD -j ts-forward\n", 1)
			},
			"unreachable DSM hook",
		},
		{
			"builtin_policy_change", 2, 0,
			func(s string) string { return strings.Replace(s, "-P INPUT ACCEPT\n", "-P INPUT DROP\n", 1) },
			"DSM IPv4 filter changed during reconciliation",
		},
		{"read_error", 2, 0, nil, readFailure.Error()},
		{
			"during_immediate_readback", 3, 1,
			func(s string) string { return s + foreign },
			"did not produce the expected table",
		},
		{
			"before_later_write", 4, 1,
			func(s string) string { return s + foreign },
			"DSM IPv4 filter changed during reconciliation",
		},
		{
			"nodivert", 2, 0,
			func(s string) string { return s + foreign },
			"DSM IPv4 filter changed during reconciliation",
		},
		{
			"hard_nat_error_after_safe_filter_drift", 4, 1,
			func(s string) string { return s + foreign },
			"rule in undeclared chain POSTROUTING",
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f, cfg := newDSMPartialRuleFixture(t)
			if tc.name == "before_later_write" {
				filter := f.read(t, "iptables.filter")
				f.writeFile(t, "iptables.filter", strings.Replace(filter, "-A ts-forward -o tailscale0 -j ACCEPT\n", "", 1))
			}
			reads := 0
			f.runner.ipt4 = &dsmFaultyRuleProvider{
				iptablesProvider: f.runner.ipt4.(*iptablesProvider),
				onRead: func() error {
					reads++
					if reads != tc.driftRead {
						return nil
					}
					if tc.change == nil {
						return readFailure
					}
					f.writeFile(t, "iptables.filter", tc.change(f.read(t, "iptables.filter")))
					if tc.name == "hard_nat_error_after_safe_filter_drift" {
						f.writeFile(t, "iptables.nat", strings.Replace(ownedV4NAT, "-P POSTROUTING ACCEPT\n", "", 1))
					}
					return nil
				},
			}
			var err error
			if tc.name == "nodivert" {
				err = f.runner.SetSynologyNoDivertRules(cfg)
			} else {
				err = f.runner.ReconcileSynologyRules(cfg, nil)
			}
			if err == nil || !strings.Contains(err.Error(), tc.message) {
				t.Fatalf("reconciliation = %v, want error containing %q", err, tc.message)
			}
			if reads != tc.driftRead {
				t.Errorf("unsafe outcome retried after %d reads, got %d reads in total", tc.driftRead, reads)
			}
			if writes := dsmOwnedWrites(t, f); len(writes) != tc.wantWrites {
				t.Errorf("issued %d writes, want %d: %q", len(writes), tc.wantWrites, writes)
			}
		})
	}
}

func TestDSMOwnedRuleWriteVerification(t *testing.T) {
	for _, tc := range []struct {
		name     string
		writeErr bool
	}{
		{name: "success_without_progress"},
		{name: "partial_port_change", writeErr: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f, cfg := newDSMOwnedRulesFixture(t)
			provider := f.runner.ipt4.(*iptablesProvider)
			if err := f.runner.ReconcileSynologyRules(cfg, nil); err != nil {
				t.Fatal(err)
			}
			failure := errors.New("mock write failed")
			attempted := 0
			f.runner.ipt4 = &dsmFaultyRuleProvider{iptablesProvider: provider, onInsert: func() error {
				attempted++
				if tc.writeErr {
					return failure
				}
				return nil
			}}
			cfg.PortV4 = 41645
			if err := f.runner.ReconcileSynologyRules(cfg, nil); err == nil || tc.writeErr && !errors.Is(err, failure) {
				t.Fatalf("port repair = %v", err)
			}
			if attempted != 1 {
				t.Fatalf("made %d insertion attempts after retiring the old UDP row", attempted)
			}
			f.runner.ipt4 = provider
			if err := f.runner.ReconcileSynologyRules(cfg, nil); err != nil {
				t.Fatal(err)
			}
			if got := f.read(t, "iptables.filter"); strings.Contains(got, "--dport 41641 ") || !strings.Contains(got, "--dport 41645 ") {
				t.Fatal("verified retry did not retain the new port")
			}
		})
	}
}

func TestDSMNodivertPreservesManualHooksAndUnknownRows(t *testing.T) {
	f, cfg := newDSMOwnedRulesFixture(t)
	// The operator attaches IPv4 manually. Leave IPv6 without hooks.
	v6Unhooked := strings.ReplaceAll(ownedV6Filter, "-A INPUT -j ts-input\n", "")
	v6Unhooked = strings.ReplaceAll(v6Unhooked, "-A FORWARD -j ts-forward\n", "")
	f.writeFile(t, "ip6tables.filter", v6Unhooked)
	f.write(t, "iptables", dsmManglePolicies+dsmForeignMangle)
	f.write(t, "ip6tables", dsmManglePolicies+dsmForeignMangle)
	if err := f.runner.SetSynologyNoDivertRules(cfg); err != nil {
		t.Fatal(err)
	}
	if got := len(dsmOwnedWrites(t, f)); got != 0 {
		t.Fatalf("unchanged nodivert issued %d writes", got)
	}
	if err := f.runner.ReconcileSynologyRules(cfg, &cfg); err == nil {
		t.Fatal("nodivert to on adopted operator attachments")
	}
	if err := f.runner.RemoveSynologyRules(true, false, &cfg); err == nil {
		t.Fatal("nodivert to off removed operator attachments")
	}
	if got := len(dsmOwnedWrites(t, f)); got != 0 {
		t.Fatalf("ambiguous transition issued %d writes", got)
	}

	// Start a new unhooked instance with unknown data in a dedicated child.
	f = newNodivertFixture(t)
	v4Unhooked := f.read(t, "iptables.filter")
	foreign := v4Unhooked + "-A ts-forward -j DROP\n"
	f.writeFile(t, "iptables.filter", foreign)
	if err := f.runner.SetSynologyNoDivertRules(cfg); err == nil {
		t.Fatal("off to nodivert accepted unproven child contents")
	}
	if got := len(dsmOwnedWrites(t, f)); got != 0 {
		t.Fatalf("unproven child contents caused %d writes", got)
	}
	f.writeFile(t, "iptables.filter", v4Unhooked)
	if err := f.runner.SetSynologyNoDivertRules(cfg); err != nil {
		t.Fatal(err)
	}
	for _, call := range dsmOwnedWrites(t, f) {
		if strings.Contains(call, " -t mangle ") || strings.Contains(call, " -j ts-") {
			t.Fatalf("nodivert setup installed a hook or connmark: %q", call)
		}
	}
	writes := len(dsmOwnedWrites(t, f))
	f.writeFile(t, "iptables.filter", f.read(t, "iptables.filter")+"-A ts-forward -j DROP\n")
	if err := f.runner.RemoveSynologyRules(true, false, &cfg); err == nil {
		t.Fatal("nodivert to off discarded an unproven child rule")
	}
	if got := len(dsmOwnedWrites(t, f)); got != writes {
		t.Fatalf("unproven child contents caused %d cleanup writes", got-writes)
	}
}

func newNodivertFixture(t *testing.T) dsmMangleFixture {
	t.Helper()
	f := newDSMMangleFixture(t, true)
	f.writeFile(t, "iptables.filter", synologyFilterPolicies+"-N ts-forward\n")
	f.writeFile(t, "ip6tables.filter", synologyFilterPolicies)
	f.writeFile(t, "iptables.nat", "-P PREROUTING ACCEPT\n-P INPUT ACCEPT\n-P OUTPUT ACCEPT\n-P POSTROUTING ACCEPT\n")
	return f
}
