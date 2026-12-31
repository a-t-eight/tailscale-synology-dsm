// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

//go:build linux && !ts_omit_iptables

package linuxfw

import (
	"errors"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/coreos/go-iptables/iptables"
	"tailscale.com/version/distro"
)

const synologyFilterPolicies = "-P INPUT ACCEPT\n-P FORWARD ACCEPT\n-P OUTPUT ACCEPT\n"

func TestSynologyTableTopology(t *testing.T) {
	const declarations = "-N DEFAULT_INPUT\n-N ts-input\n-N ts-forward\n-N FOREIGN\n"
	for _, tt := range []struct {
		name  string
		rules string
		want  string
		err   bool
	}{
		{name: "direct", rules: "-A INPUT -j ts-input\n", want: "INPUT"},
		{name: "delegated", rules: "-A INPUT -j FOREIGN\n-A INPUT -j DEFAULT_INPUT\n-A DEFAULT_INPUT -j ts-input\n", want: "DEFAULT_INPUT"},
		{name: "conditional", rules: "-A INPUT -i eth0 -j DEFAULT_INPUT\n-A INPUT -i lo -j ts-input\n"},
		{name: "foreign", rules: "-A FOREIGN -j ts-input\n"},
		{name: "comment", rules: "-A INPUT -m comment --comment \"rule text -j ts-input\" -j FOREIGN\n"},
		{name: "similar_target", rules: "-N ts-input-other\n-A INPUT -j ts-input-other\n"},
		{name: "detached_hook", rules: "-A DEFAULT_INPUT -j ts-input\n", err: true},
		{name: "conditional_delegation", rules: "-A INPUT -i eth0 -j DEFAULT_INPUT\n-A DEFAULT_INPUT -j ts-input\n", err: true},
		{name: "delegation_after_terminal", rules: "-A INPUT -j DROP\n-A INPUT -j DEFAULT_INPUT\n-A DEFAULT_INPUT -j ts-input\n", err: true},
		{name: "hook_after_goto", rules: "-A INPUT -g FOREIGN\n-A INPUT -j ts-input\n", err: true},
		{name: "hook_after_terminal_with_options", rules: "-A INPUT -j DEFAULT_INPUT\n-A DEFAULT_INPUT -j REJECT --reject-with icmp-port-unreachable\n-A DEFAULT_INPUT -j ts-input\n", err: true},
		{name: "extra_alias_reference", rules: "-A INPUT -j DEFAULT_INPUT\n-A DEFAULT_INPUT -j ts-input\n-A FOREIGN -g DEFAULT_INPUT\n", err: true},
		{name: "hook_after_terminal", rules: "-A INPUT -j DEFAULT_INPUT\n-A DEFAULT_INPUT -j RETURN\n-A DEFAULT_INPUT -j ts-input\n", err: true},
		{name: "both_parents", rules: "-A INPUT -j DEFAULT_INPUT\n-A INPUT -j ts-input\n-A DEFAULT_INPUT -j ts-input\n", err: true},
		{name: "duplicate", rules: "-A INPUT -j ts-input\n-A INPUT -j ts-input\n", err: true},
		{name: "duplicate_delegation", rules: "-A INPUT -j DEFAULT_INPUT\n-A INPUT -j DEFAULT_INPUT\n", err: true},
		{name: "undeclared_rule_source", rules: "-A UNKNOWN -j ts-input\n", err: true},
		{name: "truncated", rules: "-A INPUT -j ts-input", err: true},
		{name: "missing_target", rules: "-A INPUT -j\n", err: true},
		{name: "bad_quote", rules: "-A INPUT -m comment --comment \"unclosed\n", err: true},
		{name: "duplicate_declaration", rules: "-N ts-input\n", err: true},
	} {
		t.Run(tt.name, func(t *testing.T) {
			hooks, err := parseSynologyTable("filter", synologyFilterPolicies+declarations+tt.rules)
			if (err != nil) != tt.err {
				t.Fatalf("parseSynologyTable error = %v, want error %v", err, tt.err)
			}
			if err == nil && hooks[0].parent != tt.want {
				t.Fatalf("physical parent = %q, want %q", hooks[0].parent, tt.want)
			}
		})
	}
	for _, output := range []string{
		"",
		"-P INPUT ACCEPT\n-N ts-input\n",
		"-P OUTPUT ACCEPT\n-P POSTROUTING ACCEPT\n-P PREROUTING ACCEPT\n",
		synologyFilterPolicies + "-A INPUT -j ts-input\n",
	} {
		if _, err := parseSynologyTable("filter", output); err == nil {
			t.Errorf("accepted incomplete filter listing %q", output)
		}
	}
}

type fakeSynologyIPTables struct {
	*fakeIPTables
	readErr     map[string]error
	reads       map[string]int
	createAlias bool
	noProgress  bool
}

func newFakeSynologyIPTables() *fakeSynologyIPTables {
	p := &fakeSynologyIPTables{
		fakeIPTables: newFakeIPTables(),
		readErr:      make(map[string]error),
		reads:        make(map[string]int),
	}
	p.n["nat/INPUT"] = nil
	return p
}

func (p *fakeSynologyIPTables) listTable(table string) (string, error) {
	p.reads[table]++
	if err := p.readErr[table]; err != nil {
		return "", err
	}
	builtins := []string{"INPUT", "FORWARD", "OUTPUT"}
	policies := synologyFilterPolicies
	if table == "nat" {
		builtins = []string{"PREROUTING", "INPUT", "OUTPUT", "POSTROUTING"}
		policies = "-P PREROUTING ACCEPT\n-P INPUT ACCEPT\n-P OUTPUT ACCEPT\n-P POSTROUTING ACCEPT\n"
	}
	var listing strings.Builder
	listing.WriteString(policies)
	chains := slices.Sorted(maps.Keys(p.n))
	for _, key := range chains {
		name, ok := strings.CutPrefix(key, table+"/")
		if ok && !slices.Contains(builtins, name) {
			fmt.Fprintf(&listing, "-N %s\n", name)
		}
	}
	for _, key := range chains {
		name, ok := strings.CutPrefix(key, table+"/")
		if ok {
			for _, rule := range p.n[key] {
				fmt.Fprintf(&listing, "-A %s %s\n", name, rule)
			}
		}
	}
	return listing.String(), nil
}

func (p *fakeSynologyIPTables) List(table, chain string) ([]string, error) {
	if chain == "INPUT" || chain == "FORWARD" || chain == "POSTROUTING" || chain == "" {
		return nil, errors.New("DSM named built-in listing failed")
	}
	return p.fakeIPTables.List(table, chain)
}

func (p *fakeSynologyIPTables) Exists(table, chain string, args ...string) (bool, error) {
	return false, errors.New("hook checks cannot distinguish exit status 1 from an unreadable table")
}

func (p *fakeSynologyIPTables) Append(table, chain string, args ...string) error {
	if p.noProgress {
		return nil
	}
	if p.createAlias && slices.Equal(args, []string{"-j", tsChain(chain)}) {
		alias := "DEFAULT_" + chain
		if err := p.NewChain(table, alias); err != nil {
			return err
		}
		if err := p.fakeIPTables.Append(table, chain, "-j", alias); err != nil {
			return err
		}
		chain = alias
	}
	return p.fakeIPTables.Append(table, chain, args...)
}

func (p *fakeSynologyIPTables) Insert(table, chain string, pos int, args ...string) error {
	if p.noProgress {
		return nil
	}
	return p.fakeIPTables.Insert(table, chain, pos, args...)
}

func (p *fakeSynologyIPTables) Delete(table, chain string, args ...string) error {
	if p.noProgress {
		return nil
	}
	return p.fakeIPTables.Delete(table, chain, args...)
}

func synologyFixture(working bool) (*iptablesRunner, *fakeSynologyIPTables, *fakeSynologyIPTables) {
	v4, v6 := newFakeSynologyIPTables(), newFakeSynologyIPTables()
	for _, ipt := range []*fakeSynologyIPTables{v4, v6} {
		ipt.n["filter/INPUT_FIREWALL"] = []string{"-p tcp -j DROP"}
		ipt.n["filter/FORWARD_FIREWALL"] = []string{"-i guest -j DROP"}
		ipt.n["filter/INPUT"] = []string{"-j INPUT_FIREWALL"}
		ipt.n["filter/FORWARD"] = []string{"-j FORWARD_FIREWALL"}
		ipt.n["filter/ts-input"] = nil
		ipt.n["filter/ts-forward"] = nil
		if working {
			ipt.n["filter/INPUT"] = append(ipt.n["filter/INPUT"], "-j DEFAULT_INPUT")
			ipt.n["filter/DEFAULT_INPUT"] = []string{"-j ts-input"}
		}
		if ipt == v4 || working {
			ipt.n["filter/FORWARD"] = append(ipt.n["filter/FORWARD"], "-j DEFAULT_FORWARD")
			ipt.n["filter/DEFAULT_FORWARD"] = nil
			if working {
				ipt.n["filter/DEFAULT_FORWARD"] = []string{"-j ts-forward"}
			}
		}
	}
	v4.n["nat/POSTROUTING"] = []string{"-j DEFAULT_POSTROUTING"}
	v4.n["nat/DEFAULT_POSTROUTING"] = nil
	v4.n["nat/ts-postrouting"] = nil
	if working {
		v4.n["nat/DEFAULT_POSTROUTING"] = []string{"-j ts-postrouting"}
	}
	return &iptablesRunner{
		ipt4: v4, ipt6: v6, synology: true, v6Available: true, v6FilterAvailable: true,
	}, v4, v6
}

func expectSynologyHooks(t *testing.T, r *iptablesRunner, want bool) {
	t.Helper()
	if got, err := r.HasTailscaleHooks(); err != nil || got != want {
		t.Fatalf("HasTailscaleHooks = (%t, %v), want (%t, nil)", got, err, want)
	}
}

func TestSynologyHistoricalHookLifecycle(t *testing.T) {
	t.Run("July_working_snapshot", func(t *testing.T) {
		r, v4, v6 := synologyFixture(true)
		expectSynologyHooks(t, r, true)
		if v4.reads["filter"] != 1 || v4.reads["nat"] != 1 || v6.reads["filter"] != 1 || v6.reads["nat"] != 0 {
			t.Fatalf("unexpected table reads: IPv4 %v, IPv6 %v", v4.reads, v6.reads)
		}
		if err := r.AddHooks(); err != nil {
			t.Fatal(err)
		}
		// An already healthy table is only read once during AddHooks.
		if v4.reads["filter"] != 2 || v4.reads["nat"] != 2 || v6.reads["filter"] != 2 {
			t.Fatalf("healthy hooks triggered a write: IPv4 %v, IPv6 %v", v4.reads, v6.reads)
		}
	})
	t.Run("phase_5G_setup_and_repair", func(t *testing.T) {
		r, v4, v6 := synologyFixture(false)
		v6.createAlias = true
		expectSynologyHooks(t, r, false)
		setup := func() {
			t.Helper()
			if err := r.PrepareSynologyNetfilterChains(); err != nil {
				t.Fatal(err)
			}
			if err := r.AddHooks(); err != nil {
				t.Fatal(err)
			}
			if err := r.AddBase("tailscale0"); err != nil {
				t.Fatal(err)
			}
			if err := r.AddSNATRule(); err != nil {
				t.Fatal(err)
			}
			expectSynologyHooks(t, r, true)
			if got := v4.n["filter/INPUT"]; !slices.Equal(got, []string{"-j INPUT_FIREWALL", "-j ts-input"}) {
				t.Errorf("direct IPv4 INPUT order = %v", got)
			}
			if got := v4.n["filter/FORWARD"]; !slices.Equal(got, []string{"-j FORWARD_FIREWALL", "-j DEFAULT_FORWARD"}) {
				t.Errorf("delegated IPv4 FORWARD order = %v", got)
			}
			if got := v6.n["filter/INPUT"]; !slices.Equal(got, []string{"-j INPUT_FIREWALL", "-j DEFAULT_INPUT"}) {
				t.Errorf("redirected IPv6 INPUT order = %v", got)
			}
			for _, p := range []*fakeSynologyIPTables{v4, v6} {
				if got := p.n["filter/ts-input"]; !slices.Equal(got, []string{"-i tailscale0 -j ACCEPT"}) {
					t.Errorf("ts-input base rules = %v", got)
				}
			}
			if got := v4.n["nat/ts-postrouting"]; len(got) != 1 || !strings.HasSuffix(got[0], " -j MASQUERADE") {
				t.Errorf("ts-postrouting rules = %v", got)
			}
		}
		setup()
		delete(v6.n, "filter/ts-forward")
		v6.n["filter/DEFAULT_FORWARD"] = nil
		expectSynologyHooks(t, r, false)
		setup()

		v4.n["filter/FOREIGN"] = []string{"-i lo -j ts-input", "-g ts-input"}
		if err := r.DelHooks(t.Logf); err != nil {
			t.Fatal(err)
		}
		if complete, err := r.HasTailscaleHooks(); err == nil || complete {
			t.Fatal("foreign reference established a managed hook")
		}
		if err := r.DelBase(); err != nil {
			t.Fatal(err)
		}
		if err := r.DelChains(); err != nil {
			t.Fatal(err)
		}
		if got := v4.n["filter/FOREIGN"]; !slices.Equal(got, []string{"-i lo -j ts-input", "-g ts-input"}) {
			t.Errorf("foreign references changed: %v", got)
		}
		if got := v4.n["filter/ts-input"]; !slices.Equal(got, []string{"-i tailscale0 -j ACCEPT"}) {
			t.Errorf("referenced child changed: %v", got)
		}
		if _, exists := v4.n["nat/ts-postrouting"]; exists {
			t.Error("cleanup did not remove the unreferenced NAT chain")
		}
	})
}

func TestSynologyHookAndChainMutationGuards(t *testing.T) {
	readErr := errors.New("xtables lock busy")
	for _, tt := range []struct {
		name    string
		breakIt func(*fakeSynologyIPTables)
	}{
		{"read_failed_in_last_table", func(v4 *fakeSynologyIPTables) { v4.readErr["nat"] = readErr }},
		{"duplicate_in_last_table", func(v4 *fakeSynologyIPTables) {
			v4.n["nat/DEFAULT_POSTROUTING"] = []string{"-j ts-postrouting", "-j ts-postrouting"}
		}},
		{"orphan_in_last_table", func(v4 *fakeSynologyIPTables) {
			v4.n["nat/POSTROUTING"] = nil
			v4.n["nat/DEFAULT_POSTROUTING"] = []string{"-j ts-postrouting"}
		}},
	} {
		t.Run(tt.name, func(t *testing.T) {
			r, v4, v6 := synologyFixture(true)
			tt.breakIt(v4)
			v6.n["filter/ts-input"] = []string{"-i tailscale0 -j ACCEPT"}
			before, err := v6.listTable("filter")
			if err != nil {
				t.Fatal(err)
			}
			for _, f := range []func() error{
				r.PrepareSynologyNetfilterChains, r.AddChains, r.AddHooks, r.DelBase, r.DelChains,
				func() error { return r.DelHooks(t.Logf) },
			} {
				if err := f(); err == nil {
					t.Fatal("operation treated an unreadable or ambiguous table as writable")
				}
				if after, _ := v6.listTable("filter"); after != before {
					t.Fatal("operation changed IPv6 filter before validating IPv4 NAT")
				}
			}
		})
	}
	t.Run("foreign_references_block_managed_setup", func(t *testing.T) {
		r, v4, _ := synologyFixture(true)
		v4.n["filter/ts-input"] = []string{"-i tailscale0 -j ACCEPT"}
		v4.n["nat/DEFAULT_POSTROUTING"] = append(v4.n["nat/DEFAULT_POSTROUTING"], "-o eth0 -j ts-postrouting")
		if complete, err := r.HasTailscaleHooks(); complete || err == nil {
			t.Fatalf("HasTailscaleHooks = (%t, %v), want reference conflict", complete, err)
		}
		if err := r.PrepareSynologyNetfilterChains(); err == nil {
			t.Fatal("managed setup accepted an extra reference")
		}
		if got := v4.n["filter/ts-input"]; len(got) != 1 {
			t.Error("managed setup flushed children before detecting the conflict")
		}
		if err := r.AddHooks(); err == nil {
			t.Fatal("AddHooks accepted an extra reference")
		}
		if err := r.AddChains(); err != nil {
			t.Fatalf("no-divert setup must allow operator-managed references: %v", err)
		}
		if got := v4.n["nat/DEFAULT_POSTROUTING"]; len(got) != 2 {
			t.Errorf("no-divert setup changed caller rules: %v", got)
		}
	})
	t.Run("blocked_insertion_leaves_chains_intact", func(t *testing.T) {
		r, v4, _ := synologyFixture(false)
		v4.n["nat/POSTROUTING"] = []string{"-j DROP"}
		v4.n["filter/ts-input"] = []string{"-i tailscale0 -j ACCEPT"}
		if err := r.PrepareSynologyNetfilterChains(); err == nil {
			t.Fatal("setup accepted a parent with no reachable insertion point")
		}
		if got := v4.n["filter/ts-input"]; len(got) != 1 {
			t.Error("setup flushed a child before validating NAT")
		}
	})
	t.Run("insert_no_progress", func(t *testing.T) {
		r, v4, _ := synologyFixture(false)
		v4.noProgress = true
		if err := r.AddHooks(); err == nil {
			t.Fatal("AddHooks succeeded without installing a hook")
		}
	})
	t.Run("delete_no_progress", func(t *testing.T) {
		r, v4, _ := synologyFixture(true)
		v4.noProgress = true
		if err := r.DelHooks(t.Logf); err == nil {
			t.Fatal("DelHooks succeeded with a retained hook")
		}
	})
}

func TestSynologyTableReaderUsesSelectedProvider(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "iptables")
	script := "#!/bin/sh\n" +
		"case \"$*\" in\n" +
		"  --version) echo 'iptables v1.8.10 (legacy)' ;;\n" +
		"  '-t filter -S --wait 5') printf '%s' \"$DSM_TABLE\" ;;\n" +
		"  *) exit 1 ;;\n" +
		"esac\n"
	if err := os.WriteFile(path, []byte(script), 0755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir)
	p, err := newIPTablesForDistro(iptables.ProtocolIPv4, distro.Synology)
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", t.TempDir())
	t.Setenv("DSM_TABLE", synologyFilterPolicies)
	if got, err := p.listTable("filter"); got != synologyFilterPolicies || err != nil {
		t.Fatalf("listTable = (%q, %v), want complete listing via %s", got, err, path)
	}
	if _, err := p.List("filter", "INPUT"); err == nil {
		t.Fatal("named built-in listing succeeded in the DSM fixture")
	}
}

func TestSynologyStandaloneCleanup(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("PATH", dir)
	script := `#!/bin/sh
if [ "$1" = --version ]; then
    echo "${0##*/} v1.8.10 (legacy)"
    exit 0
fi
[ "$1" = -t ] || exit 1
file="$DSM_MOCK_TABLES/${0##*/}.$2"
case "$3" in
    -S)
        [ "$*" = "-t $2 -S --wait 5" ] || exit 1
        /bin/cat "$file"
        ;;
    -D)
        [ "$*" = "-t $2 -D $4 -j $6 --wait 5" ] || exit 1
        /bin/sed -i "/^-A $4 -j $6$/d" "$file"
        ;;
    -X)
        [ "$*" = "-t $2 -X $4 --wait 5" ] || exit 1
        /bin/sed -i "/^-N $4$/d" "$file"
        ;;
    *) exit 1 ;;
esac
`
	t.Setenv("DSM_MOCK_TABLES", dir)
	if err := os.WriteFile(filepath.Join(dir, "iptables"), []byte(script), 0755); err != nil {
		t.Fatal(err)
	}
	_, v4, _ := synologyFixture(true)
	filter, _ := v4.listTable("filter")
	nat, _ := v4.listTable("nat")
	for name, data := range map[string]string{"iptables.filter": filter, "iptables.nat": nat} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
	}
	// Disabled IPv6 needs no provider. An active IPv6 table requires one.
	if err := clearSynologyRules(synologyActiveTables{filter: true, nat: true}, synologyActiveTables{}, nil); err != nil {
		t.Fatalf("IPv4-only cleanup: %v", err)
	}
	for name, data := range map[string]string{"iptables.filter": filter, "iptables.nat": nat} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := clearSynologyRules(synologyActiveTables{filter: true, nat: true}, synologyActiveTables{nat: true}, nil); err == nil {
		t.Fatal("cleanup accepted an enabled IPv6 table with no provider")
	}
	if err := os.WriteFile(filepath.Join(dir, "ip6tables"), []byte(script), 0755); err != nil {
		t.Fatal(err)
	}
	// The enabled IPv6 NAT table is missing. Standalone cleanup must not
	// remove IPv4 rules based on an incomplete set of enabled table reads.
	if err := clearSynologyRules(synologyActiveTables{filter: true, nat: true}, synologyActiveTables{nat: true}, nil); err == nil {
		t.Fatal("standalone cleanup succeeded despite the unreadable IPv6 NAT table")
	}
	v4Filter := filepath.Join(dir, "iptables.filter")
	if got, err := os.ReadFile(v4Filter); string(got) != filter || err != nil {
		t.Fatalf("IPv4 filter changed during a failed read: %q, %v", got, err)
	}
	if err := os.WriteFile(filepath.Join(dir, "ip6tables.nat"), []byte(nat), 0600); err != nil {
		t.Fatal(err)
	}
	if err := clearSynologyRules(synologyActiveTables{filter: true, nat: true}, synologyActiveTables{nat: true}, nil); err != nil {
		t.Fatal(err)
	}
	for _, file := range []string{v4Filter, filepath.Join(dir, "iptables.nat"), filepath.Join(dir, "ip6tables.nat")} {
		got, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		if strings.Contains(string(got), "ts-") {
			t.Errorf("%s still has Tailscale hooks or children", file)
		}
		if !strings.Contains(string(got), "DEFAULT_") {
			t.Errorf("%s lost its DSM delegation", file)
		}
	}
}
