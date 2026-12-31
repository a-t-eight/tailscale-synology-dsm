// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

//go:build linux

package linuxfw

import (
	"fmt"
	"maps"
	"slices"
	"strings"

	"github.com/kballard/go-shellquote"
)

type synologyActiveTables struct {
	filter, nat, mangle bool
}

// synologyTableReader reads the whole table because DSM may reject a named
// builtin listing or show a logical alias for the physical attachment.
type synologyTableReader interface {
	iptablesInterface
	listTable(table string) (string, error)
}

type synologyHook struct {
	parent   string // physical parent of an existing exact jump
	insertIn string // parent argument used to install a missing jump
	append   bool   // preserve the current builtin rule order
	child    string
	declared bool
	hasRules bool
	foreign  bool // a reference to the child that this runner does not own
}

type synologyHookTable struct {
	ipt        synologyTableReader
	family     string
	name       string
	hooks      []synologyHook
	listing    synologyTableListing
	attempt    *synologyReconcileAttempt // nil outside netfilter-on reconciliation
	standalone bool
}

func (t *synologyHookTable) read() error {
	out, err := t.ipt.listTable(t.name)
	if err != nil {
		if t.standalone {
			return fmt.Errorf("cannot list DSM %s %s table", t.family, t.name)
		}
		return fmt.Errorf("listing DSM %s %s table: %w", t.family, t.name, err)
	}
	t.listing, err = decodeSynologyTable(t.name, out)
	if err != nil && t.standalone {
		return fmt.Errorf("malformed DSM %s %s table listing", t.family, t.name)
	}
	if err == nil {
		t.hooks, err = t.listing.hooks(t.name)
	}
	if err != nil {
		return fmt.Errorf("checking DSM %s %s table: %w", t.family, t.name, err)
	}
	return nil
}

// parseSynologyTable validates the table shape before making any inference
// about an absent hook. A hook must be an exact jump to its declared child
// from the builtin or via the builtin's single exact DSM delegation.
func parseSynologyTable(table, output string) ([]synologyHook, error) {
	listing, err := decodeSynologyTable(table, output)
	if err != nil {
		return nil, err
	}
	return listing.hooks(table)
}

type synologyTableListing struct {
	chains map[string]string // "-N" or the builtin policy
	rules  map[string][][]string
}

func (s synologyTableListing) equal(other synologyTableListing) bool {
	return maps.Equal(s.chains, other.chains) &&
		maps.EqualFunc(s.rules, other.rules, func(a, b [][]string) bool {
			return slices.EqualFunc(a, b, slices.Equal)
		})
}

func (s synologyTableListing) clone() synologyTableListing {
	return synologyTableListing{maps.Clone(s.chains), maps.Clone(s.rules)}
}

// matchesRuleRemoval checks the complete table after deletion of an owned
// row. DSM's legacy provider can also prune the now-empty DEFAULT_* chain
// and its only incoming jump, as part of the same deletion. Callers prove
// ownership before issuing the command and pass the listing from before it.
func (s synologyTableListing) matchesRuleRemoval(chain string, args []string, actual synologyTableListing) bool {
	rows := s.rules[chain]
	matches := func(row []string) bool { return slices.Equal(row, args) }
	pos := slices.IndexFunc(rows, matches)
	if pos < 0 || slices.ContainsFunc(rows[pos+1:], matches) {
		return false
	}
	want := s.clone()
	want.replaceRules(chain, slices.Delete(slices.Clone(rows), pos, pos+1))
	if want.equal(actual) {
		return true
	}
	builtin, delegated := strings.CutPrefix(chain, "DEFAULT_")
	policy := s.chains[builtin]
	if !delegated || s.chains[chain] != "-N" || (policy != "ACCEPT" && policy != "DROP") ||
		len(rows) != 1 || countSynologyReferences(s.rules, chain) != 1 {
		return false
	}
	incoming := s.rules[builtin]
	jump := slices.IndexFunc(incoming, func(row []string) bool {
		return slices.Equal(row, []string{"-j", chain})
	})
	if jump < 0 {
		return false
	}
	delete(want.chains, chain)
	want.replaceRules(builtin, slices.Delete(slices.Clone(incoming), jump, jump+1))
	return want.equal(actual)
}

func decodeSynologyTable(table, output string) (synologyTableListing, error) {
	builtins := []string{"INPUT", "FORWARD", "OUTPUT"}
	switch table {
	case "nat":
		builtins = []string{"PREROUTING", "INPUT", "OUTPUT", "POSTROUTING"}
	case "mangle":
		builtins = []string{"PREROUTING", "INPUT", "FORWARD", "OUTPUT", "POSTROUTING"}
	case "raw":
		builtins = []string{"PREROUTING", "OUTPUT"}
	}
	if !strings.HasSuffix(output, "\n") {
		return synologyTableListing{}, fmt.Errorf("missing complete table listing")
	}
	chains := make(map[string]string)
	rules := make(map[string][][]string)
	for lineNo, line := range strings.Split(strings.TrimSuffix(output, "\n"), "\n") {
		fields, err := shellquote.Split(line)
		if err != nil || len(fields) < 2 || fields[1] == "" {
			return synologyTableListing{}, fmt.Errorf("invalid table listing line %d", lineNo+1)
		}
		op, chain := fields[0], fields[1]
		switch op {
		case "-P", "-N":
			if _, exists := chains[chain]; exists {
				return synologyTableListing{}, fmt.Errorf("duplicate declaration of %s", chain)
			}
			if op == "-P" && (len(fields) != 3 || !slices.Contains(builtins, chain) || fields[2] != "ACCEPT" && fields[2] != "DROP") ||
				op == "-N" && (len(fields) != 2 || slices.Contains(builtins, chain)) {
				return synologyTableListing{}, fmt.Errorf("invalid declaration of %s", chain)
			}
			chains[chain] = fields[len(fields)-1]
			if op == "-N" {
				chains[chain] = op
			}
		case "-A":
			if chains[chain] == "" {
				return synologyTableListing{}, fmt.Errorf("rule in undeclared chain %s", chain)
			}
			args := fields[2:]
			if len(args) > 0 && (len(args) == 1 || !synologyOpaqueValueOption(args[len(args)-2])) {
				last := args[len(args)-1]
				switch last {
				case "-j", "-g", "--jump", "--goto", "!":
					return synologyTableListing{}, fmt.Errorf("incomplete rule in %s", chain)
				}
				if synologyOpaqueValueOption(last) {
					return synologyTableListing{}, fmt.Errorf("incomplete rule in %s", chain)
				}
			}
			rules[chain] = append(rules[chain], args)
		default:
			return synologyTableListing{}, fmt.Errorf("unexpected table listing line %d", lineNo+1)
		}
	}
	for _, chain := range builtins {
		if chains[chain] == "" {
			return synologyTableListing{}, fmt.Errorf("missing builtin policy for %s", chain)
		}
	}
	return synologyTableListing{chains, rules}, nil
}

func (s synologyTableListing) hooks(table string) ([]synologyHook, error) {
	parents := []string{"INPUT", "FORWARD"}
	if table == "nat" {
		parents = []string{"POSTROUTING"}
	}
	chains, rules := s.chains, s.rules

	var hooks []synologyHook
	for _, builtin := range parents {
		child, alias := tsChain(builtin), "DEFAULT_"+builtin
		hook := synologyHook{
			insertIn: builtin,
			child:    child,
			declared: chains[child] == "-N",
			hasRules: len(rules[child]) != 0,
		}
		delegations, delegationReachable, builtinTerminates := scanSynologyJumps(rules[builtin], alias)
		if delegations > 1 || delegations == 1 && (chains[alias] != "-N" || !delegationReachable) {
			return nil, fmt.Errorf("ambiguous DSM delegation from %s to %s", builtin, alias)
		}
		direct, directReachable, _ := scanSynologyJumps(rules[builtin], child)
		viaAlias, aliasReachable, _ := scanSynologyJumps(rules[alias], child)
		delegates := delegations == 1 && countSynologyReferences(rules, alias) == 1
		switch {
		case direct+viaAlias > 1:
			return nil, fmt.Errorf("duplicate DSM hooks for %s", child)
		case direct == 1 && !directReachable:
			return nil, fmt.Errorf("unreachable DSM hook %s to %s", builtin, child)
		case viaAlias == 1 && (!delegates || !aliasReachable):
			return nil, fmt.Errorf("orphaned DSM hook %s to %s", alias, child)
		case direct+viaAlias != 0 && !hook.declared:
			return nil, fmt.Errorf("missing declaration of hooked chain %s", child)
		case direct == 1:
			hook.parent = builtin
		case viaAlias == 1:
			hook.parent = alias
		}
		if delegates {
			// Install inside DSM's delegated chain so builtin policy and
			// the position of its delegation remain intact.
			hook.insertIn = alias
		} else {
			hook.append = true
			if hook.parent == "" && (chains[alias] == "-N" || builtinTerminates) {
				// We cannot safely append after a terminal or let DSM
				// redirect to a detached alias.
				hook.insertIn = ""
			}
		}
		refs := countSynologyReferences(rules, child)
		if refs != 0 && !hook.declared {
			return nil, fmt.Errorf("missing declaration of referenced chain %s", child)
		}
		hook.foreign = refs > direct+viaAlias
		hooks = append(hooks, hook)
	}
	return hooks, nil
}

func synologyOpaqueValueOption(arg string) bool {
	switch arg {
	case "--comment", "--string", "--hex-string":
		return true
	}
	return false
}

func countSynologyReferences(rules map[string][][]string, target string) int {
	n := 0
	for _, chainRules := range rules {
		for _, args := range chainRules {
			for j := 0; j+1 < len(args); j++ {
				arg := args[j]
				if synologyOpaqueValueOption(arg) {
					j++
					continue
				}
				if (arg == "-j" || arg == "--jump" || arg == "-g" || arg == "--goto") && args[j+1] == target {
					n++
					break
				}
			}
		}
	}
	return n
}

// scanSynologyJumps recognizes explicit unconditional terminals in this
// chain. It does not infer what a caller's packet matches or whether a
// separate policy chain returns control.
func scanSynologyJumps(rules [][]string, target string) (count int, reachable, terminates bool) {
	for _, args := range rules {
		if len(args) < 2 {
			continue
		}
		switch args[0] {
		case "-g", "--goto":
			terminates = true
		case "-j":
			if len(args) == 2 && args[1] == target {
				count++
				reachable = reachable || !terminates
			}
			switch args[1] {
			// iptables -S renders matches before -j, so trailing
			// options here describe the target rather than a match.
			case "ACCEPT", "DROP", "REJECT", "RETURN", "QUEUE", "NFQUEUE",
				"DNAT", "SNAT", "MASQUERADE", "REDIRECT", "NETMAP":
				terminates = true
			}
		}
	}
	return count, reachable, terminates
}

// readSynologyHooks reads and validates all enabled tables before the caller
// can mutate any of them. Read each table once, even when it has two hooks.
func (i *iptablesRunner) readSynologyHooks() ([]synologyHookTable, error) {
	return i.readSynologyHookTables(
		synologyActiveTables{filter: true, nat: true},
		synologyActiveTables{filter: i.HasIPV6Filter(), nat: i.HasIPV6NAT()},
		false,
	)
}

func (i *iptablesRunner) readSynologyHookTables(active4, active6 synologyActiveTables, standalone bool) ([]synologyHookTable, error) {
	if i.reconcileProbeErr != nil {
		return nil, i.reconcileProbeErr
	}
	var tables []synologyHookTable
	add := func(ipt iptablesInterface, table string) error {
		provider, ok := ipt.(synologyTableReader)
		if !ok {
			return fmt.Errorf("no DSM reader for %s table", table)
		}
		family := "IPv4"
		if ipt != i.ipt4 {
			family = "IPv6"
		}
		t := synologyHookTable{ipt: provider, family: family, name: table, standalone: standalone}
		if err := t.read(); err != nil {
			return err
		}
		tables = append(tables, t)
		return nil
	}
	for _, t := range [...]struct {
		ipt   iptablesInterface
		table string
		on    bool
	}{
		{i.ipt4, "filter", active4.filter},
		{i.ipt6, "filter", active6.filter},
		{i.ipt4, "nat", active4.nat},
		{i.ipt6, "nat", active6.nat},
	} {
		if t.on {
			if err := add(t.ipt, t.table); err != nil {
				return nil, err
			}
		}
	}
	return tables, nil
}

func (t synologyHookTable) checkManagedHook(hook synologyHook, requireChild bool) error {
	switch {
	case hook.foreign:
		return fmt.Errorf("extra reference to DSM %s %s/%s", t.family, t.name, hook.child)
	case requireChild && !hook.declared:
		return fmt.Errorf("missing child declaration for DSM %s %s/%s", t.family, t.name, hook.child)
	case hook.insertIn == "":
		return fmt.Errorf("no reachable parent for DSM %s %s/%s", t.family, t.name, hook.child)
	}
	return nil
}

func (i *iptablesRunner) hasSynologyHooks() (bool, error) {
	tables, err := i.readSynologyHooks()
	if err != nil {
		return false, err
	}
	complete := true
	for _, t := range tables {
		for _, hook := range t.hooks {
			if err := t.checkManagedHook(hook, false); err != nil {
				return false, err
			}
			complete = complete && hook.parent != ""
		}
	}
	return complete, nil
}

func (i *iptablesRunner) changeSynologyHooks(add bool) error {
	tables, err := i.readSynologyHooks()
	if err != nil {
		return err
	}
	if add {
		for _, t := range tables {
			for _, hook := range t.hooks {
				if err := t.checkManagedHook(hook, true); err != nil {
					return err
				}
			}
		}
	}
	for _, t := range tables {
		for n := range t.hooks {
			hook := t.hooks[n]
			if add {
				if err := t.checkManagedHook(hook, true); err != nil {
					return err
				}
			}
			if add && hook.parent == "" {
				if hook.append {
					// DSM can create a DEFAULT_* delegation during a
					// logical write. A direct append preserves policy too.
					err = t.ipt.Append(t.name, hook.insertIn, "-j", hook.child)
				} else {
					err = t.ipt.Insert(t.name, hook.insertIn, 1, "-j", hook.child)
				}
			} else if !add && hook.parent != "" {
				err = t.ipt.Delete(t.name, hook.parent, "-j", hook.child)
			} else {
				continue
			}
			if err != nil {
				return fmt.Errorf("updating DSM %s %s hook for %s: %w", t.family, t.name, hook.child, err)
			}
			if err := t.read(); err != nil {
				return err
			}
			if (t.hooks[n].parent != "") != add {
				return fmt.Errorf("DSM %s %s hook for %s did not change", t.family, t.name, hook.child)
			}
		}
		for _, hook := range t.hooks {
			if add {
				if err := t.checkManagedHook(hook, true); err != nil {
					return err
				}
			}
			if (hook.parent != "") != add {
				return fmt.Errorf("DSM %s %s hook for %s changed during update", t.family, t.name, hook.child)
			}
		}
	}
	return nil
}

type synologyChainOperation int

const (
	synologyPrepareChains synologyChainOperation = iota
	synologyFlushChains
	synologyDeleteChains
)

// PrepareSynologyNetfilterChains checks that the parent paths can be used
// before the router flushes or creates children for hooked mode.
func (i *iptablesRunner) PrepareSynologyNetfilterChains() error {
	return i.changeSynologyChains(synologyPrepareChains, true)
}

// changeSynologyChains keeps chain creation and cleanup guarded by the same
// complete table reads as hook changes. Cleanup leaves referenced chains
// intact so it cannot change the behavior of an unrelated jump.
func (i *iptablesRunner) changeSynologyChains(op synologyChainOperation, requireHookParent bool) error {
	tables, err := i.readSynologyHooks()
	if err != nil {
		return err
	}
	check := func(t synologyHookTable, hook synologyHook) error {
		switch {
		case requireHookParent:
			return t.checkManagedHook(hook, false)
		case op == synologyDeleteChains && hook.parent != "":
			return fmt.Errorf("DSM %s %s/%s is still hooked", t.family, t.name, hook.child)
		}
		return nil
	}
	for _, t := range tables {
		for _, hook := range t.hooks {
			if err := check(t, hook); err != nil {
				return err
			}
		}
	}
	for _, t := range tables {
		for n := range t.hooks {
			hook := t.hooks[n]
			if err := check(t, hook); err != nil {
				return err
			}
			if hook.foreign && op != synologyPrepareChains {
				continue
			}
			switch {
			case !hook.declared && op == synologyPrepareChains:
				err = t.ipt.NewChain(t.name, hook.child)
			case !hook.declared:
				continue
			case hook.hasRules:
				err = t.ipt.ClearChain(t.name, hook.child)
			case op != synologyDeleteChains:
				continue
			}
			if err == nil && op == synologyDeleteChains {
				err = t.ipt.DeleteChain(t.name, hook.child)
			}
			if err != nil {
				return fmt.Errorf("updating DSM %s %s/%s: %w", t.family, t.name, hook.child, err)
			}
			if err := t.read(); err != nil {
				return err
			}
			actual := t.hooks[n]
			if actual.declared != (op != synologyDeleteChains) || actual.hasRules {
				return fmt.Errorf("DSM %s %s/%s did not reach the expected chain state", t.family, t.name, hook.child)
			}
		}
	}
	return nil
}
