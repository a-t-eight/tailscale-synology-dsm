// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

//go:build linux && !ts_omit_iptables

package linuxfw

import (
	"errors"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

const (
	ownedV4Filter = synologyFilterPolicies +
		"-N DEFAULT_INPUT\n-N INPUT_FIREWALL\n-N ts-input\n-N ts-forward\n" +
		"-A INPUT -j INPUT_FIREWALL\n-A INPUT -j DEFAULT_INPUT\n" +
		"-A DEFAULT_INPUT -j ts-input\n-A INPUT_FIREWALL -i eth0 -j DROP\n" +
		"-A FORWARD -j ts-forward\n" +
		"-A ts-input -s 100.101.102.104/32 -i lo -j ACCEPT\n" +
		"-A ts-input -i tailscale0 -j ACCEPT\n" +
		"-A ts-input -s 100.115.92.0/23 ! -i tailscale0 -j RETURN\n" +
		"-A ts-input -s 100.64.0.0/10 ! -i tailscale0 -j DROP\n" +
		"-A ts-input -p udp -m udp --dport 41641 -j ACCEPT\n" +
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

func TestDSMOwnedRuleWriteVerification(t *testing.T) {
	for _, tc := range []struct {
		name                 string
		writeErr, concurrent bool
	}{
		{name: "success_without_progress"},
		{name: "partial_port_change", writeErr: true},
		{name: "external_change_before_write", concurrent: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f, cfg := newDSMOwnedRulesFixture(t)
			provider := f.runner.ipt4.(*iptablesProvider)
			if err := f.runner.ReconcileSynologyRules(cfg, nil); err != nil {
				t.Fatal(err)
			}
			failure := errors.New("mock write failed")
			attempted, reads := 0, 0
			f.runner.ipt4 = &dsmFaultyRuleProvider{iptablesProvider: provider, onInsert: func() error {
				attempted++
				if tc.writeErr {
					return failure
				}
				return nil
			}, onRead: func() error {
				reads++
				if tc.concurrent && reads == 2 {
					path := filepath.Join(f.dir, "iptables.filter")
					return os.WriteFile(path, []byte(strings.Replace(ownedV4Filter, "-A INPUT_FIREWALL -i eth0 -j DROP\n", "-A INPUT_FIREWALL -i eth0 -j RETURN\n", 1)), 0600)
				}
				return nil
			}}
			cfg.PortV4 = 41645
			if err := f.runner.ReconcileSynologyRules(cfg, nil); err == nil || tc.writeErr && !errors.Is(err, failure) {
				t.Fatalf("port repair = %v", err)
			}
			if tc.concurrent {
				if attempted != 0 || len(dsmOwnedWrites(t, f)) != 0 {
					t.Fatal("snapshot change allowed a write")
				}
			} else if attempted != 1 {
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
