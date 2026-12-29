// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

//go:build linux && !ts_omit_iptables

package linuxfw

import (
	"fmt"
	"net/netip"
	"slices"
	"strconv"

	"tailscale.com/net/tsaddr"
)

// clearSynologyOwnedRules proves ownership in every enabled table before
// deleting any row. Standalone cleanup has no in-memory router state.
func (r *iptablesRunner) clearSynologyOwnedRules(mangle4, mangle6 bool) error {
	tables, err := r.readSynologyHooks()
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
	mangle, err := r.readSynologyMangle(mangle4, mangle6)
	if err != nil {
		return err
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
	return checkSynologyMangleUnchanged(mangle)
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
