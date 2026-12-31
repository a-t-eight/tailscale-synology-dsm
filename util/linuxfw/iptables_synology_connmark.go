// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

//go:build linux

package linuxfw

import (
	"errors"
	"fmt"
	"slices"
	"strconv"
	"strings"
)

type connmarkRule struct {
	builtin   string
	state     string
	match     string
	operation string
}

var connmarkRules = [...]connmarkRule{
	{"PREROUTING", "ESTABLISHED,RELATED", "connmark", "--restore-mark"},
	{"OUTPUT", "NEW", "mark", "--save-mark"},
}

func (rule connmarkRule) args() []string {
	return []string{
		"-m", "conntrack", "--ctstate", rule.state,
		"-m", rule.match, "!", "--mark", "0x0/" + fwmarkMask,
		"-j", "CONNMARK", rule.operation, "--nfmask", fwmarkMask, "--ctmask", fwmarkMask,
	}
}

func (rule connmarkRule) matches(args []string) bool {
	if len(args) != 16 || !slices.Equal(args[:3], []string{"-m", "conntrack", "--ctstate"}) ||
		!slices.Equal(args[4:8], []string{"-m", rule.match, "!", "--mark"}) ||
		!slices.Equal(args[9:12], []string{"-j", "CONNMARK", rule.operation}) {
		return false
	}
	// iptables renders the conntrack state bitset in its own order.
	if args[3] != rule.state && (rule.builtin != "PREROUTING" || args[3] != "RELATED,ESTABLISHED") {
		return false
	}
	value, mask, ok := synologyMarkAndMask(args[8])
	firstMask, firstOK := synologyMarkNumber(args[13])
	secondMask, secondOK := synologyMarkNumber(args[15])
	explicitMasks := args[12] == "--nfmask" && args[14] == "--ctmask" ||
		args[12] == "--ctmask" && args[14] == "--nfmask"
	return ok && value == 0 && mask == fwmarkMaskNum && explicitMasks &&
		firstOK && firstMask == fwmarkMaskNum && secondOK && secondMask == fwmarkMaskNum
}

type synologyMangleTable struct {
	listing   synologyTableListing
	connmarks [len(connmarkRules)]synologyConnmarkPlacement
}

type synologyConnmarkPlacement struct {
	parent string
	args   []string // the owned row as rendered by the provider, if present
}

func (t *synologyMangleTable) checkConnmarks() error {
	refs := make(map[string]int)
	var owned [len(connmarkRules)]string
	for chain, rows := range t.listing.rules {
		for pos, args := range rows {
			j := synologyMangleJump(args)
			if j < 0 {
				continue
			}
			target := args[j+1]
			refs[target]++
			switch target {
			case "MARK", "TPROXY", "HMARK":
				if mask, ok := synologyMarkTargetMask(target, args[j+2:]); !ok || mask&fwmarkMaskNum != 0 {
					return fmt.Errorf("competing packet mark write")
				}
			case "CONNMARK":
				own := false
				for n, rule := range connmarkRules {
					if !rule.matches(args) {
						continue
					}
					if owned[n] != "" || pos != 0 {
						return fmt.Errorf("duplicate or displaced %s CONNMARK rule", rule.builtin)
					}
					owned[n] = chain
					t.connmarks[n].args = args
					own = true
					break
				}
				if !own {
					if mask, ok := synologyMarkTargetMask(target, args[j+2:]); !ok || mask&fwmarkMaskNum != 0 {
						return fmt.Errorf("competing connection mark write")
					}
				}
			}
		}
	}
	for n, rule := range connmarkRules {
		parent := rule.builtin
		alias := "DEFAULT_" + parent
		if _, declared := t.listing.chains[alias]; declared || refs[alias] != 0 {
			count, reachable, _ := scanSynologyJumps(t.listing.rules[parent], alias)
			if !declared || refs[alias] != 1 || count != 1 || !reachable {
				return fmt.Errorf("ambiguous DSM delegation for %s CONNMARK rule", parent)
			}
			if owned[n] != parent {
				parent = alias
			}
		}
		if owned[n] != "" && owned[n] != parent {
			return fmt.Errorf("unexpected parent for %s CONNMARK rule", rule.builtin)
		}
		t.connmarks[n].parent = parent
	}
	return nil
}

// synologyMangleJump finds the table target while treating string-valued
// match arguments as opaque. iptables -S emits extension options after the
// target, so nothing that follows the real jump can start another one.
func synologyMangleJump(args []string) int {
	for i := 0; i+1 < len(args); i++ {
		switch args[i] {
		case "--comment", "--string", "--hex-string":
			i++
		case "-j", "--jump", "-g", "--goto":
			return i
		}
	}
	return -1
}

func synologyMarkNumber(raw string) (uint32, bool) {
	base := 10
	if strings.HasPrefix(raw, "0x") || strings.HasPrefix(raw, "0X") {
		base, raw = 16, raw[2:]
	} else if len(raw) > 1 && raw[0] == '0' {
		return 0, false
	}
	value, err := strconv.ParseUint(raw, base, 32)
	return uint32(value), err == nil
}

func synologyMarkAndMask(raw string) (value, mask uint32, ok bool) {
	valueText, maskText, masked := strings.Cut(raw, "/")
	value, ok = synologyMarkNumber(valueText)
	if !ok {
		return 0, 0, false
	}
	if !masked {
		return value, ^uint32(0), true
	}
	mask, ok = synologyMarkNumber(maskText)
	return value, mask, ok
}

// synologyMarkTargetMask returns an upper bound of bits a parsed target can
// modify. MARK and CONNMARK use (old & ^mask) ^ value for --set-xmark.
// In a save or restore, *both* masks matter: masked source bits can be XORed
// into the destination even where the destination mask did not clear a bit.
func synologyMarkTargetMask(target string, args []string) (uint32, bool) {
	if target == "CONNMARK" && len(args) != 0 && (args[0] == "--save-mark" || args[0] == "--restore-mark") {
		nfmask, ctmask := ^uint32(0), ^uint32(0)
		nfSet, ctSet := false, false
		for pairs := args[1:]; len(pairs) != 0; pairs = pairs[2:] {
			if len(pairs) < 2 {
				return 0, false
			}
			mask, ok := synologyMarkNumber(pairs[1])
			if !ok {
				return 0, false
			}
			switch {
			case pairs[0] == "--nfmask" && !nfSet:
				nfmask, nfSet = mask, true
			case pairs[0] == "--ctmask" && !ctSet:
				ctmask, ctSet = mask, true
			case pairs[0] == "--mask" && len(args) == 3:
				// The older single-mask form proves the affected bits,
				// but doesn't establish ownership of a dual-mask rule.
				return mask, true
			default:
				// This includes shifted transfers, whose effect cannot be
				// determined by the two unshifted masks alone.
				return 0, false
			}
		}
		return nfmask | ctmask, true
	}
	if target == "TPROXY" {
		var affected uint32
		seen := make(map[string]bool)
		for len(args) != 0 {
			if len(args) < 2 || seen[args[0]] {
				return 0, false
			}
			switch args[0] {
			case "--on-ip", "--on-port":
			case "--tproxy-mark":
				value, mask, ok := synologyMarkAndMask(args[1])
				if !ok {
					return 0, false
				}
				affected = value | mask
			default:
				return 0, false
			}
			seen[args[0]] = true
			args = args[2:]
		}
		return affected, seen["--tproxy-mark"]
	}
	if target == "HMARK" || len(args) != 2 {
		return 0, false
	}
	switch args[0] {
	case "--set-xmark", "--set-mark":
		value, mask, ok := synologyMarkAndMask(args[1])
		return value | mask, ok
	case "--and-mark":
		value, ok := synologyMarkNumber(args[1])
		return ^value, ok
	case "--or-mark", "--xor-mark":
		return synologyMarkNumber(args[1])
	default:
		return 0, false
	}
}

// synologyManglePending tracks unsettled builtin insertions for one
// family. A later read must not adopt a delegate introduced by a failed
// insertion at a different builtin position.
type synologyManglePending [len(connmarkRules)]bool

type synologyMangleProvider struct {
	ipt        synologyTableReader
	family     string
	last       synologyMangleTable
	pending    *synologyManglePending
	standalone bool
}

func (p synologyMangleProvider) read() (synologyMangleTable, error) {
	out, err := p.ipt.listTable("mangle")
	if err != nil {
		if p.standalone {
			return synologyMangleTable{}, fmt.Errorf("cannot list DSM %s mangle table", p.family)
		}
		return synologyMangleTable{}, fmt.Errorf("listing DSM %s mangle table: %w", p.family, err)
	}
	listing, err := decodeSynologyTable("mangle", out)
	if err != nil && p.standalone {
		return synologyMangleTable{}, fmt.Errorf("malformed DSM %s mangle table listing", p.family)
	}
	t := synologyMangleTable{listing: listing}
	if err == nil {
		err = t.checkConnmarks()
	}
	if err != nil {
		return synologyMangleTable{}, fmt.Errorf("checking DSM %s mangle table: %w", p.family, err)
	}
	return t, nil
}

func (r *iptablesRunner) readSynologyMangle(v4, v6 bool) ([]synologyMangleProvider, error) {
	return r.readSynologyMangleTables(v4, v6, false)
}

func (r *iptablesRunner) readSynologyMangleTables(v4, v6, standalone bool) ([]synologyMangleProvider, error) {
	if r.reconcileProbeErr != nil {
		return nil, r.reconcileProbeErr
	}
	var providers []synologyMangleProvider
	for family, f := range [...]struct {
		name    string
		ipt     iptablesInterface
		enabled bool
	}{
		{"IPv4", r.ipt4, v4},
		{"IPv6", r.ipt6, v6},
	} {
		if !f.enabled {
			continue
		}
		ipt, ok := f.ipt.(synologyTableReader)
		if !ok {
			return nil, fmt.Errorf("no DSM %s mangle table reader", f.name)
		}
		p := synologyMangleProvider{ipt: ipt, family: f.name, pending: &r.synologyManglePending[family], standalone: standalone}
		t, err := p.read()
		if err != nil {
			return nil, err
		}
		p.last = t
		providers = append(providers, p)
	}
	return providers, nil
}

func mangleDelegateFirst(t synologyTableListing, builtin, alias string) bool {
	rows := t.rules[builtin]
	return len(rows) != 0 && slices.Equal(rows[0], []string{"-j", alias})
}

func checkPendingManglePlacement(providers []synologyMangleProvider) error {
	for _, p := range providers {
		for n, rule := range connmarkRules {
			if !p.pending[n] {
				continue
			}
			alias := "DEFAULT_" + rule.builtin
			if _, declared := p.last.listing.chains[alias]; declared && !mangleDelegateFirst(p.last.listing, rule.builtin, alias) {
				return fmt.Errorf("DSM %s mangle/%s retains a delegate outside the requested first position", p.family, rule.builtin)
			}
			// The full read proved either removal of the delegate or the
			// correct position. An empty displaced delegate still fails:
			// a subsequent insert into it would recreate the same problem.
			p.pending[n] = false
		}
	}
	return nil
}

// CheckSynologyConnmark reports whether all enabled DSM mangle tables have
// the required rules. An ambiguous or unreadable table is an error.
func (r *iptablesRunner) CheckSynologyConnmark() (bool, error) {
	providers, err := r.readSynologyMangle(true, r.HasIPV6Filter())
	if err != nil {
		return false, err
	}
	if err := checkPendingManglePlacement(providers); err != nil {
		return false, err
	}
	for _, p := range providers {
		for _, rule := range p.last.connmarks {
			if rule.args == nil {
				return false, nil
			}
		}
	}
	return true, nil
}

// removeFirstMangleRow changes only the local map entry, preserving any
// earlier snapshot's rule slice for comparison.
func removeFirstMangleRow(rules map[string][][]string, chain string) {
	if len(rules[chain]) == 1 {
		delete(rules, chain)
	} else {
		rules[chain] = rules[chain][1:]
	}
}

// checkMangleProgress ensures the provider changed exactly one owned row.
// During a builtin insertion DSM may introduce a newly declared delegate;
// its sole incoming jump and sole inserted rule are checked by the parser.
func checkMangleProgress(before, after synologyMangleTable, index int, add bool) bool {
	want, got := before.connmarks[index], after.connmarks[index]
	if !add {
		if got.args != nil {
			return false
		}
		before.listing = before.listing.clone()
		removeFirstMangleRow(before.listing.rules, want.parent)
		return before.listing.equal(after.listing)
	}
	if got.args == nil {
		return false
	}
	after.listing = after.listing.clone()
	removeFirstMangleRow(after.listing.rules, got.parent)
	if want.parent != got.parent {
		alias := "DEFAULT_" + want.parent
		if got.parent != alias || len(after.listing.rules[alias]) != 0 ||
			!mangleDelegateFirst(after.listing, want.parent, alias) {
			return false
		}
		delete(after.listing.chains, alias)
		removeFirstMangleRow(after.listing.rules, want.parent)
	}
	return before.listing.equal(after.listing)
}

func changeSynologyMangle(providers []synologyMangleProvider, add bool) error {
	if add {
		if err := checkPendingManglePlacement(providers); err != nil {
			return err
		}
	}
	changed := false
	for i := range providers {
		p := &providers[i]
		for n, rule := range connmarkRules {
			want := p.last.connmarks[n]
			if (want.args != nil) == add {
				continue
			}
			// The runner serializes its own writes. Recheck the full table
			// immediately before the separately locked provider operation.
			current, err := p.read()
			if err != nil {
				return err
			}
			if !current.listing.equal(p.last.listing) {
				return fmt.Errorf("DSM %s mangle table changed before updating %s", p.family, rule.builtin)
			}
			if add {
				if want.parent == rule.builtin {
					// Record intent before issuing the command. Both a failed
					// exit status and an unreadable table leave the outcome uncertain.
					p.pending[n] = true
				}
				err = p.ipt.Insert("mangle", want.parent, 1, rule.args()...)
			} else {
				// Match the verified content, so an unrelated row moving
				// into this position cannot be deleted by a stale index.
				err = p.ipt.Delete("mangle", want.parent, want.args...)
			}
			if err != nil {
				if exited, ok := errors.AsType[interface {
					error
					ExitStatus() int
				}](err); ok {
					return fmt.Errorf("updating DSM %s mangle/%s CONNMARK rule: provider exit status %d", p.family, rule.builtin, exited.ExitStatus())
				}
				return fmt.Errorf("updating DSM %s mangle/%s CONNMARK rule: provider command failed", p.family, rule.builtin)
			}
			after, err := p.read()
			if err != nil {
				return err
			}
			if !checkMangleProgress(p.last, after, n, add) {
				return fmt.Errorf("DSM %s mangle/%s CONNMARK rule did not change as expected", p.family, rule.builtin)
			}
			p.last = after
			changed = true
		}
	}
	if !changed {
		return nil
	}
	if err := checkSynologyMangleUnchanged(providers); err != nil {
		return err
	}
	if add {
		return checkPendingManglePlacement(providers)
	}
	return nil
}

func checkSynologyMangleUnchanged(providers []synologyMangleProvider) error {
	for _, p := range providers {
		t, err := p.read()
		if err != nil {
			return err
		}
		if !t.listing.equal(p.last.listing) {
			return fmt.Errorf("DSM %s mangle table changed during update", p.family)
		}
	}
	return nil
}
