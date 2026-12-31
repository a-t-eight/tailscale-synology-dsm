// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

//go:build linux && !ts_omit_iptables

package linuxfw

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"maps"
	"os"
	"os/exec"
	"regexp"
	"strings"
	"time"

	"tailscale.com/version/distro"
)

var synologyLegacyFamilies = [...]struct {
	name, inventory, saver string
}{
	{"IPv4", "/proc/net/ip_tables_names", "iptables-save"},
	{"IPv6", "/proc/net/ip6_tables_names", "ip6tables-save"},
}

func isSynologyLegacyTable(name string) bool {
	switch name {
	case "filter", "nat", "mangle", "raw", "security":
		return true
	}
	return false
}

// A nil family entry means legacy xtables has no proc entry for this family.
// A present empty entry means it has no tables loaded.
type synologyLegacyInventory [len(synologyLegacyFamilies)]map[string]bool

func (i synologyLegacyInventory) equal(other synologyLegacyInventory) bool {
	for family, names := range i {
		if (names == nil) != (other[family] == nil) || !maps.Equal(names, other[family]) {
			return false
		}
	}
	return true
}

func readSynologyLegacyInventory() (synologyLegacyInventory, error) {
	var inventory synologyLegacyInventory
	if _, err := os.Stat("/proc/net"); err != nil {
		return inventory, errors.New("DSM legacy table inventory is unavailable")
	}
	for family, spec := range synologyLegacyFamilies {
		data, err := os.ReadFile(spec.inventory)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return inventory, fmt.Errorf("cannot read DSM %s legacy table inventory", spec.name)
		}
		if len(data) != 0 && data[len(data)-1] != '\n' {
			return inventory, fmt.Errorf("incomplete DSM %s legacy table inventory", spec.name)
		}
		names := make(map[string]bool)
		for line := range strings.SplitSeq(strings.TrimSuffix(string(data), "\n"), "\n") {
			if line == "" && len(data) == 0 {
				break
			}
			if !isSynologyLegacyTable(line) || names[line] {
				return inventory, fmt.Errorf("unrecognized DSM %s legacy table inventory", spec.name)
			}
			names[line] = true
		}
		inventory[family] = names
	}
	if inventory[0] == nil && inventory[1] == nil {
		return inventory, errors.New("both DSM legacy table inventories are unavailable")
	}
	return inventory, nil
}

var synologySaveVersion = regexp.MustCompile("^v1\\.8\\.[0-9]+$")
var synologySaveDeclaration = regexp.MustCompile("^:([A-Za-z0-9_.-]+) (ACCEPT|DROP|-) \\[[0-9]+:[0-9]+\\]$")

func synologyLegacyProviderVersion(expected, text string, requireLegacy bool) bool {
	fields := strings.Fields(text)
	if len(fields) < 2 || len(fields) > 3 || !synologySaveVersion.MatchString(fields[1]) {
		return false
	}
	program := fields[0]
	if program != expected &&
		program != "xtables-multi" && program != "xtables-legacy-multi" {
		return false
	}
	if len(fields) == 3 {
		return fields[2] == "(legacy)"
	}
	return !requireLegacy || program == "xtables-legacy-multi"
}

func readSynologyLegacySave(family int) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	// DSM's stock providers use these paths independently of the router
	// runner. A different backend cannot establish absence in legacy.
	return runSynologyLegacySave(ctx, family, "/usr/bin/"+synologyLegacyFamilies[family].saver)
}

func runSynologyLegacyRead(ctx context.Context, family int, path string, args ...string) (string, error) {
	spec := synologyLegacyFamilies[family]
	cmd := exec.CommandContext(ctx, path, args...)
	cmd.WaitDelay = time.Second
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if ctx.Err() != nil || errors.Is(err, exec.ErrWaitDelay) {
		return "", fmt.Errorf("DSM %s legacy table read timed out", spec.name)
	}
	if err != nil || stderr.Len() != 0 {
		return "", fmt.Errorf("cannot read DSM %s legacy table provider", spec.name)
	}
	return string(out), nil
}

func checkSynologyLegacyProvider(ctx context.Context, family int, path, expected string) error {
	version, err := runSynologyLegacyRead(ctx, family, path, "--version")
	if err != nil {
		return err
	}
	if !synologyLegacyProviderVersion(expected, version, true) {
		return fmt.Errorf("unsupported DSM %s legacy table provider", synologyLegacyFamilies[family].name)
	}
	return nil
}

func runSynologyLegacySave(ctx context.Context, family int, path string) (string, error) {
	if err := checkSynologyLegacyProvider(ctx, family, path, synologyLegacyFamilies[family].saver); err != nil {
		return "", err
	}
	// With no -t, the legacy save tool enumerates the loaded tables. Disable
	// its explicit modprobe fallback if one of those tables fails to open.
	return runSynologyLegacyRead(ctx, family, path, "-M", "/bin/false")
}

type synologyStoppedSource struct {
	inventory func() (synologyLegacyInventory, error)
	save      func(family int) (string, error)
}

var synologyStoppedSystem = synologyStoppedSource{
	inventory: readSynologyLegacyInventory,
	save:      readSynologyLegacySave,
}

type synologyStoppedSnapshot [len(synologyLegacyFamilies)]map[string]synologyTableListing

// VerifySynologyNetfilterStopped reports success only after two complete,
// matching observations of active DSM legacy tables with no Tailscale
// residue. It uses no router state and issues no firewall mutation.
func VerifySynologyNetfilterStopped() error {
	if distro.Get() != distro.Synology {
		return errors.New("DSM legacy table verification requires Synology")
	}
	inventory, err := synologyStoppedSystem.inventory()
	if err != nil {
		return err
	}
	// With IPv6 present in this namespace, a missing xtables inventory
	// cannot establish absence. An IPv6-disabled kernel may lack both.
	_, ipv6Err := os.Stat("/proc/net/if_inet6")
	if ipv6Err != nil && !errors.Is(ipv6Err, os.ErrNotExist) {
		return errors.New("cannot determine DSM IPv6 inventory availability")
	}
	if err := inventory.checkManagedStopProfile(ipv6Err == nil); err != nil {
		return err
	}
	final, err := synologyStoppedSystem.stableSnapshot(inventory)
	if err != nil {
		return err
	}
	return final.checkResidue(false)
}

func (i synologyLegacyInventory) checkManagedStopProfile(ipv6 bool) error {
	if !i[0]["filter"] || !i[0]["nat"] || !i[0]["mangle"] {
		return errors.New("required DSM IPv4 legacy tables are unavailable")
	}
	if ipv6 && i[1] == nil {
		return errors.New("required DSM IPv6 legacy table inventory is unavailable")
	}
	if i[1]["filter"] && !i[1]["mangle"] {
		return errors.New("required DSM IPv6 mangle table is unavailable")
	}
	return nil
}

func (src synologyStoppedSource) stableSnapshot(inventory synologyLegacyInventory) (synologyStoppedSnapshot, error) {
	first, err := src.snapshot(inventory)
	if err != nil {
		return synologyStoppedSnapshot{}, err
	}
	second, err := src.snapshot(inventory)
	if err != nil {
		return synologyStoppedSnapshot{}, err
	}
	if err := first.checkSame(second); err != nil {
		return synologyStoppedSnapshot{}, err
	}
	return second, nil
}

func (s synologyStoppedSnapshot) checkSame(other synologyStoppedSnapshot) error {
	for family := range s {
		if !maps.EqualFunc(s[family], other[family], synologyTableListing.equal) {
			return fmt.Errorf("DSM %s legacy tables changed during observation", synologyLegacyFamilies[family].name)
		}
	}
	return nil
}

func (src synologyStoppedSource) snapshot(inventory synologyLegacyInventory) (synologyStoppedSnapshot, error) {
	var result synologyStoppedSnapshot
	for family, names := range inventory {
		if len(names) == 0 {
			continue
		}
		out, err := src.save(family)
		if err != nil {
			return result, err
		}
		tables, err := decodeSynologySave(family, out)
		if err != nil {
			return result, fmt.Errorf("malformed or incomplete DSM %s legacy table listing", synologyLegacyFamilies[family].name)
		}
		if len(tables) != len(names) {
			return result, fmt.Errorf("DSM %s legacy table listing does not match inventory", synologyLegacyFamilies[family].name)
		}
		for name := range names {
			if _, ok := tables[name]; !ok {
				return result, fmt.Errorf("DSM %s legacy table listing does not match inventory", synologyLegacyFamilies[family].name)
			}
		}
		result[family] = tables
	}
	if err := src.checkInventory(inventory); err != nil {
		return result, err
	}
	return result, nil
}

func (src synologyStoppedSource) checkInventory(want synologyLegacyInventory) error {
	got, err := src.inventory()
	if err != nil {
		return err
	}
	if !got.equal(want) {
		return errors.New("DSM legacy table inventory changed during observation")
	}
	return nil
}

func decodeSynologySave(family int, output string) (map[string]synologyTableListing, error) {
	invalid := errors.New("invalid legacy table listing")
	if !strings.HasSuffix(output, "\n") || strings.ContainsAny(output, "\x00\r") {
		return nil, invalid
	}
	tables := make(map[string]synologyTableListing)
	var name string
	var listing strings.Builder
	generated, committed, haveRules := false, false, false
	for line := range strings.SplitSeq(strings.TrimSuffix(output, "\n"), "\n") {
		switch {
		case !generated && !committed && strings.HasPrefix(line, "# Generated by "):
			provider, stamp, ok := strings.Cut(strings.TrimPrefix(line, "# Generated by "), " on ")
			if !ok || stamp == "" || !synologyLegacyProviderVersion(synologyLegacyFamilies[family].saver, provider, false) {
				return nil, invalid
			}
			generated = true
		case generated && name == "" && strings.HasPrefix(line, "*"):
			name = strings.TrimPrefix(line, "*")
			if _, seen := tables[name]; seen || !isSynologyLegacyTable(name) {
				return nil, invalid
			}
			haveRules = false
		case name != "" && line == "COMMIT":
			table, err := decodeSynologyTable(name, listing.String())
			if err != nil {
				return nil, invalid
			}
			tables[name] = table
			listing.Reset()
			name, generated, committed = "", false, true
		case committed && strings.HasPrefix(line, "# Completed on ") && line != "# Completed on ":
			committed = false
		case name != "" && strings.HasPrefix(line, "-A "):
			fmt.Fprintln(&listing, line)
			haveRules = true
		case name != "" && !haveRules && strings.HasPrefix(line, ":"):
			m := synologySaveDeclaration.FindStringSubmatch(line)
			if m == nil {
				return nil, invalid
			}
			if m[2] == "-" {
				fmt.Fprintln(&listing, "-N", m[1])
			} else {
				fmt.Fprintln(&listing, "-P", m[1], m[2])
			}
		default:
			return nil, invalid
		}
	}
	if generated || committed || len(tables) == 0 {
		return nil, invalid
	}
	return tables, nil
}

// managedSynologyChild identifies the only reserved chain names and tables
// that the existing standalone ownership check may take responsibility for.
func managedSynologyChild(table, chain string) bool {
	return table == "filter" && (chain == "ts-input" || chain == "ts-forward") ||
		table == "nat" && chain == "ts-postrouting"
}

func (s synologyStoppedSnapshot) checkResidue(cleanup bool) error {
	for family, tables := range s {
		for name, table := range tables {
			if reason := synologyStoppedResidue(name, table, cleanup); reason != "" {
				return fmt.Errorf("DSM %s %s: %s", synologyLegacyFamilies[family].name, name, reason)
			}
		}
	}
	return nil
}

func synologyStoppedResidue(name string, table synologyTableListing, cleanup bool) string {
	for chain := range table.chains {
		if strings.HasPrefix(chain, "ts-") && !(cleanup && managedSynologyChild(name, chain)) {
			return "Tailscale chain declaration remains"
		}
	}
	for chain, rows := range table.rules {
		if cleanup && managedSynologyChild(name, chain) {
			// The mutator separately verifies every row in this chain.
			continue
		}
		for _, args := range rows {
			if cleanup && name == "mangle" &&
				(connmarkRules[0].matches(args) || connmarkRules[1].matches(args)) {
				// The mutator separately verifies the position and parent.
				continue
			}
			if reason := synologyStoppedRuleResidue(name, table.chains, args, cleanup); reason != "" {
				return reason
			}
		}
	}
	return ""
}

func synologyStoppedRuleResidue(table string, chains map[string]string, args []string, cleanup bool) string {
	if len(args) != 0 && args[0] != "!" && !strings.HasPrefix(args[0], "-") {
		return "malformed firewall rule"
	}
	jump := -1
	for n := 0; n < len(args); n++ {
		option := args[n]
		if synologyOpaqueValueOption(option) || option == "--log-prefix" || option == "--nflog-prefix" || option == "--ulog-prefix" {
			n++
			continue
		}
		switch option {
		case "-j", "--jump", "-g", "--goto", "-i", "--in-interface", "-o", "--out-interface", "--mark",
			"-s", "--source", "-d", "--destination", "-p", "--protocol", "-m", "--match",
			"--sport", "--dport", "--source-port", "--destination-port", "--ctstate", "--state":
			if n+1 >= len(args) || args[n+1] == "" || args[n+1] == "!" || strings.HasPrefix(args[n+1], "-") {
				return "malformed firewall rule"
			}
			arg := args[n+1]
			switch option {
			case "-j", "--jump", "-g", "--goto":
				if jump >= 0 {
					return "ambiguous firewall rule target"
				}
				jump = n
				if strings.HasPrefix(arg, "ts-") && !(cleanup && option == "-j" && len(args) == 2 && managedSynologyChild(table, arg)) {
					return "reference to a Tailscale chain remains"
				}
				if (option == "-g" || option == "--goto" || strings.HasPrefix(arg, "DEFAULT_")) && chains[arg] != "-N" {
					return "reference to an undeclared firewall chain"
				}
			case "-i", "--in-interface", "-o", "--out-interface":
				if arg == "tailscale0" || arg == "tailscale+" {
					return "reference to the Tailscale interface remains"
				}
			case "--mark":
				value, mask, ok := synologyMarkAndMask(arg)
				if !ok || (value&fwmarkMaskNum != 0 || mask != ^uint32(0) && mask&fwmarkMaskNum != 0) {
					return "Tailscale or ambiguous firewall mark match remains"
				}
			}
			n++
		default:
			for _, reserved := range [...]string{"-j", "-g", "-i", "-o", "--jump=", "--goto=", "--in-interface=", "--out-interface=", "--mark="} {
				if strings.HasPrefix(option, reserved) {
					return "malformed firewall rule"
				}
			}
		}
	}
	if jump >= 0 {
		target := args[jump+1]
		switch target {
		case "CONNMARK", "MARK", "TPROXY", "HMARK":
			mask, ok := synologyMarkTargetMask(target, args[jump+2:])
			if !ok || mask&fwmarkMaskNum != 0 {
				return "Tailscale or overlapping firewall mark write remains"
			}
		}
	}
	return ""
}
