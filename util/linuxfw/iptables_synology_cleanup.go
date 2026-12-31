// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

//go:build linux && !ts_omit_iptables

package linuxfw

import (
	"context"
	"fmt"
	"net/netip"
	"os/exec"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/coreos/go-iptables/iptables"
	"tailscale.com/net/tsaddr"
)

// cleanup starts a new observation for an explicitly invoked standalone
// cleanup. An unexpected change ends the current plan. A provider delete
// may also prune an empty delegate when the verified table proves it safe.
func (src synologyStoppedSource) cleanup() error {
	inventory, err := src.inventory()
	if err != nil {
		return err
	}
	baseline, err := src.snapshot(inventory)
	if err != nil {
		return err
	}
	if err := baseline.checkResidue(true); err != nil {
		return err
	}
	review := synologyCleanupReview{src, inventory, baseline}
	active := func(names map[string]bool) synologyActiveTables {
		return synologyActiveTables{filter: names["filter"], nat: names["nat"], mangle: names["mangle"]}
	}
	return clearSynologyRules(active(inventory[0]), active(inventory[1]), &review)
}

type synologyCleanupReview struct {
	source    synologyStoppedSource
	inventory synologyLegacyInventory
	baseline  synologyStoppedSnapshot
}

func newSynologyCleanupProvider(family int, protocol iptables.Protocol) (*iptablesProvider, error) {
	spec := synologyLegacyFamilies[family]
	name := strings.TrimSuffix(spec.saver, "-save")
	path, err := exec.LookPath(name)
	if err != nil {
		return nil, fmt.Errorf("cannot locate DSM %s legacy cleanup provider", spec.name)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	if err := checkSynologyLegacyProvider(ctx, family, path, name); err != nil {
		return nil, err
	}
	ipt, err := iptables.New(iptables.IPFamily(protocol), iptables.Path(path), iptables.Timeout(synologyIPTablesWaitSeconds))
	if err != nil {
		return nil, fmt.Errorf("cannot initialize DSM %s legacy cleanup provider", spec.name)
	}
	return &iptablesProvider{IPTables: ipt, path: path}, nil
}

func clearSynologyRules(active4, active6 synologyActiveTables, review *synologyCleanupReview) error {
	r := &iptablesRunner{synology: true}
	if active4.filter || active4.nat || active4.mangle {
		ipt4, err := newSynologyCleanupProvider(0, iptables.ProtocolIPv4)
		if err != nil {
			return err
		}
		r.ipt4 = ipt4
	}
	if active6.filter || active6.nat || active6.mangle {
		ipt6, err := newSynologyCleanupProvider(1, iptables.ProtocolIPv6)
		if err != nil {
			return err
		}
		r.ipt6 = ipt6
	}
	return r.clearSynologyOwnedRules(active4, active6, review)
}

// clearSynologyOwnedRules proves ownership in every enabled table before
// deleting any row. Standalone cleanup has no in-memory router state.
func (r *iptablesRunner) clearSynologyOwnedRules(active4, active6 synologyActiveTables, review *synologyCleanupReview) error {
	tables, err := r.readSynologyHookTables(active4, active6, true)
	if err != nil {
		return err
	}
	for _, t := range tables {
		for _, hook := range t.hooks {
			if hook.foreign {
				return fmt.Errorf("extra reference to DSM %s %s/%s", t.family, t.name, hook.child)
			}
			rows := t.listing.rules[hook.child]
			if !isStandaloneSynologyChild(hook, rows, t.ipt != r.ipt4) {
				return fmt.Errorf("unrecognized rules in DSM %s %s/%s", t.family, t.name, hook.child)
			}
		}
	}
	mangle, err := r.readSynologyMangleTables(active4.mangle, active6.mangle, true)
	if err != nil {
		return err
	}
	if review != nil {
		// Compare the mutator's complete plan with the independent read,
		// then recheck the independent baseline before the first write.
		if err := review.baseline.checkSame(review.expected(tables, mangle)); err != nil {
			return err
		}
		current, err := review.source.snapshot(review.inventory)
		if err != nil {
			return err
		}
		if err := review.baseline.checkSame(current); err != nil {
			return err
		}
	}
	for n := range tables {
		t := &tables[n]
		for h := range t.hooks {
			hook := t.hooks[h]
			if err := t.removeChild(hook, true); err != nil {
				return fmt.Errorf("removing DSM %s %s/%s: %w", t.family, t.name, hook.child, err)
			}
		}
	}
	if err := changeSynologyMangle(mangle, false); err != nil {
		return err
	}
	for _, t := range tables {
		if err := t.checkUnchanged(); err != nil {
			return err
		}
	}
	if err := checkSynologyMangleUnchanged(mangle); err != nil {
		return err
	}
	if review == nil {
		return nil
	}
	final, err := review.source.stableSnapshot(review.inventory)
	if err != nil {
		return err
	}
	if err := review.expected(tables, mangle).checkSame(final); err != nil {
		return err
	}
	return final.checkResidue(false)
}

func (r *synologyCleanupReview) expected(tables []synologyHookTable, mangle []synologyMangleProvider) synologyStoppedSnapshot {
	var want synologyStoppedSnapshot
	for family, known := range r.baseline {
		if known != nil {
			want[family] = make(map[string]synologyTableListing)
		}
		for _, name := range []string{"raw", "security"} {
			if table, ok := known[name]; ok {
				want[family][name] = table
			}
		}
	}
	familyIndex := func(family string) int {
		if family == "IPv6" {
			return 1
		}
		return 0
	}
	for _, t := range tables {
		want[familyIndex(t.family)][t.name] = t.listing
	}
	for _, p := range mangle {
		want[familyIndex(p.family)]["mangle"] = p.last.listing
	}
	return want
}

// isStandaloneSynologyChild accepts an ordered subset of the DSM package
// writer's rules. An earlier cleanup or repair may have ended partway
// through. Unknown rows, duplicate rows and mixed CGNAT modes are unsafe.
func isStandaloneSynologyChild(hook synologyHook, rows [][]string, ipv6 bool) bool {
	if len(rows) == 0 {
		return true
	}
	cfg := SynologyRuleConfig{Tunnel: "tailscale0", CGNAT: CGNATModeDrop, Stateful: true, SNAT: true}
	if hook.child == "ts-input" {
		var port uint16
		for _, args := range rows {
			if addr, ok := standaloneSynologyLoopback(args, ipv6); ok {
				cfg.LocalAddrs = append(cfg.LocalAddrs, addr)
			}
			if idx := slices.Index(args, "--dport"); idx >= 0 {
				if port != 0 || idx+1 >= len(args) {
					return false
				}
				p, err := strconv.ParseUint(args[idx+1], 10, 16)
				if err != nil || p == 0 || synologyChildRuleKey(args) != synologyChildRuleKey(buildMagicsockPortRule(uint16(p))) {
					return false
				}
				port = uint16(p)
			}
		}
		if ipv6 {
			cfg.PortV6 = port
		} else {
			cfg.PortV4 = port
		}
	}

	match := func() bool {
		rules, err := cfg.rules(hook.child, ipv6)
		if err != nil {
			return false
		}
		order := make(map[string]int, len(rules))
		for _, rule := range rules {
			order[synologyChildRuleKey(rule.args)] = rule.order
		}
		previous := -1
		for _, args := range rows {
			key := synologyChildRuleKey(args)
			pos, ok := order[key]
			if !ok {
				return false
			}
			delete(order, key)
			// A previously unhooked DSM router can install its port
			// before the external CGNAT policy. The port is still unique.
			if hook.parent == "" && hook.child == "ts-input" && pos == 4 {
				continue
			}
			if pos < previous || pos == previous && !(hook.child == "ts-input" && pos == 0) {
				return false
			}
			previous = pos
		}
		return true
	}
	if match() {
		return true
	}
	if hook.child != "ts-input" || ipv6 {
		return false
	}
	cfg.CGNAT = CGNATModeReturn
	return match()
}

func standaloneSynologyLoopback(args []string, ipv6 bool) (netip.Addr, bool) {
	if len(args) != 6 {
		return netip.Addr{}, false
	}
	idx := slices.Index(args, "-s")
	if idx != 0 && idx != 2 {
		return netip.Addr{}, false
	}
	addr, err := netip.ParseAddr(args[idx+1])
	if err != nil {
		p, err := netip.ParsePrefix(args[idx+1])
		if err != nil || !p.IsSingleIP() {
			return netip.Addr{}, false
		}
		addr = p.Addr()
	}
	if addr.Zone() != "" || addr.Is4In6() || addr.Is6() != ipv6 || !tsaddr.IsTailscaleIP(addr) ||
		synologyChildRuleKey(args) != synologyChildRuleKey(loopbackRuleArgs(addr)) {
		return netip.Addr{}, false
	}
	return addr, true
}
