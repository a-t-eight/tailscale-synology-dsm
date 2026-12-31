// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

//go:build linux

package linuxfw

import (
	"errors"
	"fmt"
	"maps"
	"net/netip"
	"slices"
	"strings"

	"tailscale.com/net/tsaddr"
)

// SynologyRuleConfig is the effective configuration for the DSM iptables
// children. An empty port means that family has no magicsock rule.
type SynologyRuleConfig struct {
	Tunnel         string
	LocalAddrs     []netip.Addr
	PortV4, PortV6 uint16
	CGNAT          CGNATMode
	SNAT, Stateful bool
}

type synologyChildRule struct {
	args  []string
	order int
}

// synologyRuleState tracks exact rows seen or attempted by this runner. A
// newer Set can retire these rows even if the previous Set ended partway
// through a write or its verification.
type synologyRuleState struct {
	rows        map[string]map[string]int
	attachments map[string]bool // attempted by us since leaving nodivert
}

func loopbackRuleArgs(addr netip.Addr) []string {
	return []string{"-i", "lo", "-s", addr.String(), "-j", "ACCEPT"}
}

func inputAcceptRuleArgs(tun string) []string {
	return []string{"-i", tun, "-j", "ACCEPT"}
}

func forwardMarkRuleArgs(tun string) []string {
	return []string{"-i", tun, "-j", "MARK", "--set-mark", subnetRouteMark + "/" + fwmarkMask}
}

func forwardMarkedAcceptRuleArgs() []string {
	return []string{"-m", "mark", "--mark", subnetRouteMark + "/" + fwmarkMask, "-j", "ACCEPT"}
}

func forwardCGNATDropRuleArgs(tun string) []string {
	return []string{"-o", tun, "-s", tsaddr.CGNATRange().String(), "-j", "DROP"}
}

func forwardAcceptRuleArgs(tun string) []string {
	return []string{"-o", tun, "-j", "ACCEPT"}
}

func subnetSNATRuleArgs() []string {
	return []string{"-m", "mark", "--mark", subnetRouteMark + "/" + fwmarkMask, "-j", "MASQUERADE"}
}

func (c SynologyRuleConfig) rules(child string, ipv6 bool) ([]synologyChildRule, error) {
	var rules []synologyChildRule
	add := func(args []string, order int) { rules = append(rules, synologyChildRule{args, order}) }
	switch child {
	case "ts-input":
		// Loopback rules for distinct source addresses do not overlap. Keep
		// all of them before the policy and preserve their observed order.
		for _, addr := range c.LocalAddrs {
			if ipv6 == addr.Is6() {
				add(loopbackRuleArgs(addr), 0)
			}
		}
		add(inputAcceptRuleArgs(c.Tunnel), 1)
		port := c.PortV6
		if !ipv6 {
			port = c.PortV4
			if c.CGNAT != "" {
				cgnat, err := buildExternalCGNATRules(c.CGNAT, c.Tunnel)
				if err != nil {
					return nil, err
				}
				for n, rule := range cgnat {
					add(rule, 2+n)
				}
			}
		}
		if port != 0 {
			add(buildMagicsockPortRule(port), 4)
		}
	case "ts-forward":
		add(forwardMarkRuleArgs(c.Tunnel), 0)
		add(forwardMarkedAcceptRuleArgs(), 1)
		if !ipv6 {
			add(forwardCGNATDropRuleArgs(c.Tunnel), 2)
		}
		if c.Stateful {
			add(statefulRuleArgs(c.Tunnel), 3)
		}
		add(forwardAcceptRuleArgs(c.Tunnel), 4)
	case "ts-postrouting":
		if c.SNAT {
			add(subnetSNATRuleArgs(), 0)
		}
	}
	return rules, nil
}

// synologyChildRuleKey recognizes the source-address placement, host prefix,
// UDP match and MARK spelling emitted by the DSM provider. Other arguments
// must match exactly, including negation, target and both mark values.
func synologyChildRuleKey(args []string) string {
	var source string
	key := make([]string, 0, len(args))
	for n := 0; n < len(args); n++ {
		arg := args[n]
		switch {
		case arg == "-s" && source == "" && n+1 < len(args) &&
			(n == 0 || n == 2 && (args[0] == "-i" || args[0] == "-o") ||
				n == 3 && args[0] == "!" && args[1] == "-i"):
			n++
			source = args[n]
			if p, err := netip.ParsePrefix(source); err == nil && p.IsSingleIP() {
				source = p.Addr().String()
			}
		case arg == "-m" && n == 2 && len(args) >= 4 &&
			args[0] == "-p" && args[1] == "udp" && args[3] == "udp":
			n++
		case arg == "RELATED,ESTABLISHED" && n > 0 && args[n-1] == "--ctstate":
			key = append(key, "ESTABLISHED,RELATED")
		case arg == "--set-xmark":
			key = append(key, "--set-mark")
		default:
			key = append(key, arg)
		}
	}
	return strings.Join(append(key, source), "\x00")
}

type synologyChildPlan struct {
	want  []synologyChildRule
	known map[string]int
}

// synologyReconcileAttempt accompanies one netfilter-on plan across all
// enabled tables. A provider command can mutate a table even if it fails.
type synologyReconcileAttempt struct {
	writeAttempted bool
	recheck        bool // verify a fresh retry even if it needs no writes
}

// synologySnapshotDrift identifies compatible filter or NAT changes either
// before the first write or after all writes have been verified.
type synologySnapshotDrift struct{ error }

// ReconcileSynologyRules verifies all applicable filter and NAT tables and
// repairs only the differences from want after checking mangle. unhooked
// supplies the previously configured rules when transitioning from nodivert.
func (i *iptablesRunner) ReconcileSynologyRules(want SynologyRuleConfig, unhooked *SynologyRuleConfig) error {
	const maxAttempts = 3
	var err error
	for n := range maxAttempts {
		prior := i.synologyRuleState
		attempt := synologyReconcileAttempt{recheck: n > 0}
		err = i.reconcileSynologyRules(want, unhooked, &attempt)
		if _, ok := errors.AsType[synologySnapshotDrift](err); !ok {
			return err
		}
		if !attempt.writeAttempted {
			// Discard this stale plan's ledger. Keep any verified writes
			// from a prior attempt so a new plan can recognize them.
			i.synologyRuleState = prior
		}
	}
	return err
}

// SetSynologyNoDivertRules configures the children without creating managed
// hooks or connmark rules. Existing operator attachments stay in place.
func (i *iptablesRunner) SetSynologyNoDivertRules(want SynologyRuleConfig) error {
	return i.reconcileSynologyRules(want, nil, nil)
}

func (i *iptablesRunner) reconcileSynologyRules(want SynologyRuleConfig, unhooked *SynologyRuleConfig, attempt *synologyReconcileAttempt) error {
	attach := attempt != nil
	if want.Tunnel == "" || want.CGNAT != CGNATModeDrop && want.CGNAT != CGNATModeReturn {
		return fmt.Errorf("incomplete DSM child rule configuration")
	}
	tables, err := i.readSynologyHooks()
	if err != nil {
		return err
	}
	for n := range tables {
		tables[n].attempt = attempt
	}
	plans := make(map[string]map[string]int)
	attachments := i.synologyRuleState.attachments
	if attachments == nil {
		attachments = make(map[string]bool)
	}
	children := make(map[string]synologyChildPlan)
	for _, t := range tables {
		for _, hook := range t.hooks {
			if attach {
				if err := t.checkManagedHook(hook, false); err != nil {
					return err
				}
			}
			id := t.family + "/" + t.name + "/" + hook.child
			if attach && unhooked != nil && hook.parent != "" && !attachments[id] {
				return fmt.Errorf("external attachment to DSM %s", id)
			}
			ipv6 := t.ipt != i.ipt4
			wantRules, err := want.rules(hook.child, ipv6)
			if err != nil {
				return err
			}
			known := make(map[string]int)
			observed := make(map[string]int)
			maps.Copy(known, i.synologyRuleState.rows[id])
			if unhooked != nil {
				prior, err := unhooked.rules(hook.child, ipv6)
				if err != nil {
					return err
				}
				for _, rule := range prior {
					known[synologyChildRuleKey(rule.args)] = rule.order
				}
			}
			for _, rule := range wantRules {
				known[synologyChildRuleKey(rule.args)] = rule.order
			}
			previous := -1
			previousLoopback := hook.child == "ts-input"
			for _, args := range t.listing.rules[hook.child] {
				key := synologyChildRuleKey(args)
				order, ok := known[key]
				_, duplicate := observed[key]
				// Legacy nodivert can have UDP before or after CGNAT.
				// The verified child is emptied before it gets hooked.
				legacyUDP := unhooked != nil && hook.parent == "" && hook.child == "ts-input" && order == 4
				if !ok || duplicate || !legacyUDP && (order < previous || order == previous && !(previousLoopback && order == 0)) {
					return fmt.Errorf("unexpected rule or order in DSM %s", id)
				}
				if !legacyUDP {
					previous = order
				}
				observed[key] = order
			}
			plans[id] = observed
			children[id] = synologyChildPlan{want: wantRules, known: observed}
		}
	}
	mangleComplete, err := i.CheckSynologyConnmark()
	if err != nil {
		return err
	}
	i.synologyRuleState = synologyRuleState{rows: plans, attachments: attachments}

	changed := false
	for n := range tables {
		t := &tables[n]
		for h := range t.hooks {
			hook := t.hooks[h]
			id := t.family + "/" + t.name + "/" + hook.child
			repaired, err := t.reconcileChild(h, children[id], attach, func() { attachments[id] = true })
			if err != nil {
				return fmt.Errorf("reconciling DSM %s: %w", id, err)
			}
			changed = changed || repaired
		}
	}

	if attach && !mangleComplete {
		attempt.writeAttempted = true
		if err := i.AddConnmarkSaveRule(); err != nil {
			return err
		}
	}
	if changed || attach && !mangleComplete || attempt != nil && attempt.recheck {
		if attach {
			complete, err := i.CheckSynologyConnmark()
			if err != nil {
				return err
			}
			if !complete {
				return fmt.Errorf("DSM connmark rules missing after reconciliation")
			}
		}
		var drift error
		for _, t := range tables {
			if err := t.checkSnapshot(attempt != nil); err != nil {
				if _, ok := errors.AsType[synologySnapshotDrift](err); !ok {
					return err
				}
				if drift == nil {
					drift = err
				}
			}
		}
		return drift
	}
	return nil
}

// RemoveSynologyRules detaches the daemon's hooks and removes its connmark
// rules. When removeChains is set, it also removes the owned children.
// The last verified snapshot permits retiring our own exact child rows
// even if a later transition or its verification failed.
func (i *iptablesRunner) RemoveSynologyRules(removeChains, ownHooks bool, unhooked *SynologyRuleConfig) error {
	tables, err := i.readSynologyHooks()
	if err != nil {
		return err
	}
	for _, t := range tables {
		for _, hook := range t.hooks {
			id := t.family + "/" + t.name + "/" + hook.child
			if hook.foreign || hook.parent != "" &&
				(!ownHooks || unhooked != nil && !i.synologyRuleState.attachments[id]) {
				return fmt.Errorf("external reference to DSM %s", id)
			}
			known := maps.Clone(i.synologyRuleState.rows[id])
			if known == nil {
				known = make(map[string]int)
			}
			if unhooked != nil {
				prior, err := unhooked.rules(hook.child, t.ipt != i.ipt4)
				if err != nil {
					return err
				}
				for _, rule := range prior {
					known[synologyChildRuleKey(rule.args)] = rule.order
				}
			}
			for _, args := range t.listing.rules[hook.child] {
				key := synologyChildRuleKey(args)
				if _, ok := known[key]; !ok {
					return fmt.Errorf("unexpected or duplicate rule in DSM %s", id)
				}
				delete(known, key)
			}
		}
	}
	// Removal needs the verified physical parent even when an earlier
	// builtin insertion created a delegate at a position we cannot adopt.
	if _, err := i.readSynologyMangle(true, i.HasIPV6Filter()); err != nil {
		return err
	}
	for n := range tables {
		t := &tables[n]
		for h := range t.hooks {
			hook := t.hooks[h]
			if err := t.removeChild(hook, removeChains); err != nil {
				return fmt.Errorf("removing DSM %s %s/%s: %w", t.family, t.name, hook.child, err)
			}
		}
	}
	if err := i.DelConnmarkSaveRule(); err != nil {
		return err
	}
	for _, t := range tables {
		if err := t.checkUnchanged(); err != nil {
			return err
		}
	}
	i.synologyRuleState.attachments = nil
	if removeChains {
		i.synologyRuleState.rows = nil
	}
	return nil
}

func (t *synologyHookTable) removeChild(hook synologyHook, removeChain bool) error {
	if hook.parent != "" {
		args := []string{"-j", hook.child}
		rows := slices.Clone(t.listing.rules[hook.parent])
		n := slices.IndexFunc(rows, func(row []string) bool { return slices.Equal(row, args) })
		want := t.listing.clone()
		want.replaceRules(hook.parent, slices.Delete(rows, n, n+1))
		if err := t.mutate(want.equal, func() error {
			return t.ipt.Delete(t.name, hook.parent, args...)
		}); err != nil {
			return err
		}
	}
	if !removeChain || !hook.declared {
		return nil
	}
	if err := t.emptyChild(hook.child); err != nil {
		return err
	}
	want := t.listing.clone()
	delete(want.chains, hook.child)
	return t.mutate(want.equal, func() error {
		return t.ipt.DeleteChain(t.name, hook.child)
	})
}

func (t *synologyHookTable) reconcileChild(h int, plan synologyChildPlan, attach bool, attemptAttachment func()) (bool, error) {
	hook := t.hooks[h]
	changed := false
	if !hook.declared {
		want := t.listing.clone()
		want.chains[hook.child] = "-N"
		if err := t.mutate(want.equal, func() error {
			return t.ipt.NewChain(t.name, hook.child)
		}); err != nil {
			return false, err
		}
		changed = true
	}
	if attach && hook.parent == "" {
		// DSM requires an empty child when attaching. Ownership and
		// ordering of every existing row were checked before any write.
		if err := t.emptyChild(hook.child); err != nil {
			return false, err
		}
		clear(plan.known)
		if err := t.attachChild(h, attemptAttachment); err != nil {
			return false, err
		}
		changed = true
	}

	desired := make(map[string]synologyChildRule, len(plan.want))
	for _, r := range plan.want {
		desired[synologyChildRuleKey(r.args)] = r
	}
	for pos := len(t.listing.rules[hook.child]) - 1; pos >= 0; pos-- {
		rules := t.listing.rules[hook.child]
		args := rules[pos]
		key := synologyChildRuleKey(args)
		if _, ok := desired[key]; ok {
			continue
		}
		if err := t.deleteChildRule(hook.child, pos); err != nil {
			return false, err
		}
		delete(plan.known, key)
		changed = true
	}
	for _, rule := range plan.want {
		key := synologyChildRuleKey(rule.args)
		if _, present := plan.known[key]; present {
			continue
		}
		old := t.listing.rules[hook.child]
		pos := len(old)
		for n, args := range old {
			if desired[synologyChildRuleKey(args)].order > rule.order {
				pos = n
				break
			}
		}
		want := t.listing.clone()
		// The provider can render a newly inserted row differently.
		// Accept just that row's recognized serialization.
		match := func(actual synologyTableListing) bool {
			rows := actual.rules[hook.child]
			if len(rows) != len(old)+1 || synologyChildRuleKey(rows[pos]) != key {
				return false
			}
			want.rules[hook.child] = slices.Insert(slices.Clone(old), pos, rows[pos])
			return want.equal(actual)
		}
		plan.known[key] = rule.order // the write may succeed before a failed read
		if err := t.mutate(match, func() error {
			return t.ipt.Insert(t.name, hook.child, pos+1, rule.args...)
		}); err != nil {
			return false, err
		}
		changed = true
	}
	return changed, nil
}

// emptyChild deletes only the observed rows that the caller has already
// proven to be owned. A concurrent foreign insertion cannot be flushed.
func (t *synologyHookTable) emptyChild(chain string) error {
	for pos := len(t.listing.rules[chain]) - 1; pos >= 0; pos-- {
		if err := t.deleteChildRule(chain, pos); err != nil {
			return err
		}
	}
	return nil
}

func (t *synologyHookTable) deleteChildRule(chain string, pos int) error {
	rows := t.listing.rules[chain]
	args := rows[pos]
	want := t.listing.clone()
	want.replaceRules(chain, slices.Delete(slices.Clone(rows), pos, pos+1))
	return t.mutate(want.equal, func() error {
		return t.ipt.Delete(t.name, chain, args...)
	})
}

func (s synologyTableListing) replaceRules(chain string, rows [][]string) {
	if len(rows) == 0 {
		delete(s.rules, chain)
	} else {
		s.rules[chain] = rows
	}
}

func (t *synologyHookTable) checkUnchanged() error {
	return t.checkSnapshot(false)
}

func (t *synologyHookTable) checkSnapshot(allowReplan bool) error {
	fresh := *t
	if err := fresh.read(); err != nil {
		return err
	}
	if t.listing.equal(fresh.listing) {
		return nil
	}
	err := fmt.Errorf("DSM %s %s changed during reconciliation", t.family, t.name)
	if allowReplan && t.sameManagedState(&fresh) {
		return synologySnapshotDrift{err}
	}
	return err
}

// sameManagedState permits unrelated drift only when the managed hook parents
// and ownership, exact child rows, and builtin policies are still as reviewed.
// The caller must build a new full plan before issuing any further writes.
func (t *synologyHookTable) sameManagedState(fresh *synologyHookTable) bool {
	if !slices.Equal(t.hooks, fresh.hooks) {
		return false
	}
	for _, hook := range t.hooks {
		if !slices.EqualFunc(t.listing.rules[hook.child], fresh.listing.rules[hook.child], slices.Equal) {
			return false
		}
	}
	for name, policy := range t.listing.chains {
		if policy != "-N" && fresh.listing.chains[name] != policy {
			return false
		}
	}
	return true
}

func (t *synologyHookTable) mutate(match func(synologyTableListing) bool, change func() error) error {
	attempt := t.attempt
	if err := t.checkSnapshot(attempt != nil && !attempt.writeAttempted); err != nil {
		return err
	}
	if attempt != nil {
		attempt.writeAttempted = true
	}
	if err := change(); err != nil {
		if t.standalone {
			// Provider errors may include the exact rule or stderr.
			if status, ok := errors.AsType[interface {
				error
				ExitStatus() int
			}](err); ok {
				return fmt.Errorf("provider exit status %d", status.ExitStatus())
			}
			return errors.New("provider command failed")
		}
		return err
	}
	if err := t.read(); err != nil {
		return err
	}
	if !match(t.listing) {
		return fmt.Errorf("DSM rule update did not produce the expected table")
	}
	return nil
}

func (t *synologyHookTable) attachChild(h int, attemptAttachment func()) error {
	hook := t.hooks[h]
	parent := hook.insertIn
	row := []string{"-j", hook.child}
	want := t.listing.clone()
	rows := slices.Clone(want.rules[parent])
	if !hook.append {
		want.rules[parent] = slices.Insert(rows, 0, row)
		return t.mutate(want.equal, func() error {
			attemptAttachment()
			return t.ipt.Insert(t.name, parent, 1, row...)
		})
	}

	want.rules[parent] = append(rows, row)
	// A DSM logical write may create a fresh DEFAULT_* delegation at
	// precisely the requested append point.
	delegated := t.listing.clone()
	alias := "DEFAULT_" + parent
	delegated.chains[alias] = "-N"
	delegated.rules[parent] = append(slices.Clone(t.listing.rules[parent]), []string{"-j", alias})
	delegated.rules[alias] = [][]string{row}
	return t.mutate(func(actual synologyTableListing) bool {
		return want.equal(actual) || delegated.equal(actual)
	}, func() error {
		attemptAttachment()
		return t.ipt.Append(t.name, parent, row...)
	})
}
