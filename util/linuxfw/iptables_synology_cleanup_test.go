// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

//go:build linux && !ts_omit_iptables

package linuxfw

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/coreos/go-iptables/iptables"
	"tailscale.com/tstest"
	"tailscale.com/types/logger"
	"tailscale.com/version/distro"
)

func TestSynologyConstructorUsesActiveIPv6Tables(t *testing.T) {
	for _, tt := range []struct {
		name, tables                                         string
		disabled, wantFilter, wantNAT, omitProvider, blocked bool
	}{
		{name: "no_active_table", tables: "raw\nmangle\n", omitProvider: true},
		{name: "filter_only", tables: "filter\nmangle\n", wantFilter: true},
		{name: "nat_only", tables: "nat\n", wantNAT: true},
		{name: "disabled", tables: "filter\nnat\nmangle\n", disabled: true, omitProvider: true},
		{name: "active_with_no_provider", tables: "filter\n", omitProvider: true, blocked: true},
	} {
		t.Run(tt.name, func(t *testing.T) {
			f := newDSMMangleFixture(t, false)
			f.writeFile(t, "tables_names", tt.tables)
			if !tt.omitProvider {
				// Version is allowed for active tables. A table probe
				// poisons the ledger even if the caller ignores its result.
				provider := `#!/bin/sh
dir="$DSM_MANGLE_FIXTURE"
printf '%s\n' "$*" >> "$dir/ipv6-constructor-calls"
[ "$*" = "--version" ] || exit 1
printf '%s\n' 'ip6tables v1.8.3 (legacy)'
`
				if err := os.WriteFile(filepath.Join(f.dir, "ip6tables"), []byte(provider), 0755); err != nil {
					t.Fatal(err)
				}
			}
			tstest.Replace(t, &checkIPv6ForTest, func(logger.Logf) error {
				if tt.disabled {
					return errors.New("IPv6 disabled")
				}
				return nil
			})
			ipt4, err := newIPTablesForDistro(iptables.ProtocolIPv4, distro.Synology)
			if err != nil {
				t.Fatal(err)
			}
			r := newSynologyIPTablesRunner(ipt4, filepath.Join(f.dir, "tables_names"), t.Logf)
			if (r.reconcileProbeErr != nil) != tt.blocked || r.HasIPV6() != (!tt.disabled && !tt.blocked) ||
				r.HasIPV6Filter() != tt.wantFilter || r.HasIPV6NAT() != tt.wantNAT {
				t.Fatalf("runner capabilities IPv6=%t, filter=%t, NAT=%t, error=%v", r.HasIPV6(), r.HasIPV6Filter(), r.HasIPV6NAT(), r.reconcileProbeErr)
			}
			if tt.wantFilter || tt.wantNAT {
				if got := f.read(t, "ipv6-constructor-calls"); got != "--version\n" {
					t.Fatalf("constructor probed a table or invoked unexpected arguments: %q", got)
				}
			}
		})
	}
}

const (
	dsmCleanupFilter = "-P INPUT DROP\n-P FORWARD ACCEPT\n-P OUTPUT ACCEPT\n-N DEFAULT_INPUT\n-N DOCKER\n-A INPUT -j DOCKER\n-A INPUT -j DEFAULT_INPUT\n-A DOCKER -i eth0 -j ACCEPT\n"
	dsmCleanupNAT    = "-P PREROUTING ACCEPT\n-P INPUT ACCEPT\n-P OUTPUT ACCEPT\n-P POSTROUTING ACCEPT\n-N DEFAULT_POSTROUTING\n-A POSTROUTING -j DEFAULT_POSTROUTING\n-A DEFAULT_POSTROUTING -o eth0 -j MASQUERADE\n"

	dsmCleanupOwnedInput4   = "-N ts-input\n-A DEFAULT_INPUT -j ts-input\n-A ts-input -s 100.64.0.7/32 -i lo -j ACCEPT\n-A ts-input -i tailscale0 -j ACCEPT\n-A ts-input -s 100.115.92.0/23 ! -i tailscale0 -j RETURN\n-A ts-input -s 100.64.0.0/10 ! -i tailscale0 -j DROP\n-A ts-input -p udp -m udp --dport 41641 -j ACCEPT\n"
	dsmCleanupOwnedForward4 = "-N ts-forward\n-A FORWARD -j ts-forward\n-A ts-forward -i tailscale0 -j MARK --set-xmark 0x40000/0xff0000\n-A ts-forward -m mark --mark 0x40000/0xff0000 -j ACCEPT\n-A ts-forward -s 100.64.0.0/10 -o tailscale0 -j DROP\n-A ts-forward -o tailscale0 -m conntrack ! --ctstate RELATED,ESTABLISHED -j DROP\n-A ts-forward -o tailscale0 -j ACCEPT\n"
	dsmCleanupOwnedInput6   = "-N ts-input\n-A DEFAULT_INPUT -j ts-input\n-A ts-input -s fd7a:115c:a1e0::7/128 -i lo -j ACCEPT\n-A ts-input -i tailscale0 -j ACCEPT\n-A ts-input -p udp -m udp --dport 51000 -j ACCEPT\n"
	dsmCleanupOwnedSNAT     = "-N ts-postrouting\n-A DEFAULT_POSTROUTING -j ts-postrouting\n-A ts-postrouting -m mark --mark 0x40000/0xff0000 -j MASQUERADE\n"
)

func TestSynologyStandaloneOwnedCleanup(t *testing.T) {
	f := newDSMMangleFixture(t, true)
	foreignMangle := dsmManglePolicies + dsmForeignMangle
	f.writeFile(t, "iptables.filter", dsmCleanupFilter+dsmCleanupOwnedInput4+dsmCleanupOwnedForward4)
	f.writeFile(t, "iptables.nat", dsmCleanupNAT+dsmCleanupOwnedSNAT)
	f.writeFile(t, "ip6tables.filter", dsmCleanupFilter+dsmCleanupOwnedInput6)
	f.writeFile(t, "ip6tables.nat", dsmCleanupNAT+dsmCleanupOwnedSNAT)
	f.write(t, "iptables", dsmManglePolicies+"-A PREROUTING "+dsmRestoreMark+"\n-A OUTPUT "+dsmSaveMark+"\n"+dsmForeignMangle)
	f.write(t, "ip6tables", foreignMangle)
	active := synologyActiveTables{filter: true, nat: true, mangle: true}
	if err := clearSynologyRules(active, active, nil); err != nil {
		t.Fatal(err)
	}
	writes := len(f.writes(t))
	if writes == 0 {
		t.Fatal("expected verified deletion")
	}
	for file, want := range map[string]string{
		"iptables.filter":  dsmCleanupFilter,
		"ip6tables.filter": dsmCleanupFilter,
		"iptables.nat":     dsmCleanupNAT,
		"ip6tables.nat":    dsmCleanupNAT,
		"iptables.mangle":  foreignMangle,
		"ip6tables.mangle": foreignMangle,
	} {
		if got := f.read(t, file); got != want {
			t.Errorf("%s changed beyond expected owned rows:\n%s", file, got)
		}
	}
	if err := clearSynologyRules(active, active, nil); err != nil || len(f.writes(t)) != writes {
		t.Fatalf("second cleanup: err=%v, writes=%q", err, f.writes(t)[writes:])
	}
}

func TestSynologyStandaloneRejectsUnknownChildrenBeforeDeleting(t *testing.T) {
	for _, tt := range []struct {
		name, unknown string
	}{
		{"foreign_row", "-A ts-input -i eth0 -j ACCEPT\n"},
		{"duplicate", "-A ts-input -p udp --dport 51000 -j ACCEPT\n"},
		{"additional_port", "-A ts-input -p udp --dport 52000 -j ACCEPT\n"},
		{"out_of_range_port", "-A ts-input -p udp --dport 65536 -j ACCEPT\n"},
		{"wrong_family", "-A ts-input -s 100.64.0.7/32 -i lo -j ACCEPT\n"},
		{"foreign_reference", "-A DOCKER -j ts-input\n"},
		{"non_tailscale_address", "-A ts-input -s 2001:db8::1/128 -i lo -j ACCEPT\n"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			f := newDSMMangleFixture(t, true)
			originalMangle := dsmManglePolicies + "-A PREROUTING " + dsmRestoreMark + "\n"
			f.writeFile(t, "iptables.filter", dsmCleanupFilter+dsmCleanupOwnedInput4)
			f.writeFile(t, "iptables.nat", dsmCleanupNAT+dsmCleanupOwnedSNAT)
			f.writeFile(t, "ip6tables.filter", dsmCleanupFilter+dsmCleanupOwnedInput6+tt.unknown)
			f.write(t, "iptables", originalMangle)
			err := clearSynologyRules(synologyActiveTables{filter: true, nat: true, mangle: true}, synologyActiveTables{filter: true}, nil)
			if err == nil || !strings.Contains(err.Error(), "IPv6 filter/ts-input") {
				t.Fatalf("cleanup accepted or misdiagnosed unknown IPv6 rules: %v", err)
			}
			if got := f.writes(t); len(got) != 0 {
				t.Fatalf("cleanup wrote before checking every child: %q", got)
			}
			if got := f.read(t, "iptables.mangle"); got != originalMangle {
				t.Fatalf("cleanup changed the mangle table: %q", got)
			}
		})
	}
}
