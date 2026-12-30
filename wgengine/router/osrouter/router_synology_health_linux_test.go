// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

package osrouter

import (
	"context"
	"errors"
	"net"
	"testing"

	"tailscale.com/health"
	"tailscale.com/net/netmon"
	"tailscale.com/tstest"
	"tailscale.com/util/eventbus/eventbustest"
	"tailscale.com/util/linuxfw"
	"tailscale.com/version/distro"
)

func TestSynologyNetfilterHealthRecovered(t *testing.T) {
	for _, tt := range []struct {
		name        string
		latePublish bool
		removeHooks bool
	}{
		{name: "published_before_repair", removeHooks: true},
		{name: "published_after_repair", latePublish: true, removeHooks: true},
		{name: "verified_without_reinstalling_hooks"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			r, _, nfr := newSynologyHealthTestRouter(t)
			r.health.SetIPNState("Running", true)
			r.health.GotStreamedMapResponse()
			dnsErr := errors.New("mock independent DNS failure")
			r.health.SetDNSHealth(dnsErr)
			cfg := &Config{NetfilterMode: netfilterOn}
			if err := r.Set(cfg); err != nil {
				t.Fatal(err)
			}
			if tt.removeHooks {
				if err := nfr.DelHooks(t.Logf); err != nil {
					t.Fatal(err)
				}
			}
			wantErr := errors.New("mock DSM changed the table during Set")
			nfr.hookProbeErr = wantErr
			setErr := r.Set(cfg)
			if !errors.Is(setErr, wantErr) {
				t.Fatalf("Set error = %v, want %v", setErr, wantErr)
			}
			// These are the two interleavings of userspaceEngine.Reconfig's
			// router.Set and health publication with a periodic repair.
			if !tt.latePublish {
				r.health.SetRouterHealth(setErr)
				if got := r.health.RouterHealth(); got != setErr {
					t.Fatalf("published router health = %v, want %v", got, setErr)
				}
				if _, ok := r.health.CurrentState().Warnings[health.WarnableCode(health.SysRouter)]; !ok {
					t.Fatal("published router failure is missing from structured health")
				}
			}
			nfr.hookProbeErr = nil
			probes := nfr.hookProbeCalls
			reinstalls := nfr.addChainsCalls
			if err := r.ReconcileSynologyNetfilter(t.Context()); err != nil {
				t.Fatalf("periodic repair: %v", err)
			}
			if nfr.hookProbeCalls <= probes {
				t.Fatal("periodic repair did not verify the firewall")
			}
			if got := nfr.addChainsCalls > reinstalls; got != tt.removeHooks {
				t.Fatalf("periodic repair reinstalled hooks = %t, want %t", got, tt.removeHooks)
			}
			if tt.latePublish {
				r.health.SetRouterHealth(setErr)
			}
			if got := r.health.RouterHealth(); got != nil {
				t.Fatalf("router health after verified periodic repair = %v, want nil", got)
			}
			if _, ok := r.health.CurrentState().Warnings[health.WarnableCode(health.SysRouter)]; ok {
				t.Fatal("structured health retained the verified router failure")
			}
			if got := r.health.DNSHealth(); got != dnsErr {
				t.Fatalf("DNS health after router repair = %v, want %v", got, dnsErr)
			}
		})
	}
}

func TestSynologyNetfilterHealthRetained(t *testing.T) {
	probeErr := errors.New("mock table changed during Set")
	routeErr := errors.New("mock route installation failed")
	for _, name := range []string{
		"mixed", "joined_firewall", "route_only", "newer_health", "newer_config", "failed",
		"canceled_before", "canceled_in_flight", "closed", "skipped_disable_failed", "skipped_nodivert",
	} {
		t.Run(name, func(t *testing.T) {
			r, fake, nfr := newSynologyHealthTestRouter(t)
			cfg := &Config{NetfilterMode: netfilterOn}
			switch name {
			case "route_only":
				cfg.Routes = mustCIDRs("192.0.2.0/24")
				fake.routeErr = routeErr
			case "mixed":
				cfg.Routes = mustCIDRs("192.0.2.0/24")
				fake.routeErr = routeErr
				nfr.hookProbeErr = probeErr
			case "joined_firewall":
				nfr.hookProbeErr = errors.Join(probeErr, errors.New("mock additional firewall failure"))
			case "skipped_nodivert":
				cfg.NetfilterMode = netfilterNoDivert
				nfr.hookProbeErr = probeErr
			default:
				nfr.hookProbeErr = probeErr
			}
			setErr := r.Set(cfg)
			for _, want := range []error{fake.routeErr, nfr.hookProbeErr} {
				if want != nil && !errors.Is(setErr, want) {
					t.Fatalf("Set error = %v, want %v", setErr, want)
				}
			}
			r.health.SetRouterHealth(setErr)
			nfr.hookProbeErr = nil
			ctx := t.Context()
			var repairErr error
			switch name {
			case "newer_health":
				// A newer writer may even report the same underlying cause.
				setErr = probeErr
				r.health.SetRouterHealth(setErr)
			case "newer_config":
				cfg.Routes = mustCIDRs("192.0.2.0/24")
				fake.routeErr = routeErr
				setErr = r.Set(cfg)
				if !errors.Is(setErr, routeErr) {
					t.Fatalf("newer Set error = %v, want %v", setErr, routeErr)
				}
				r.health.SetRouterHealth(setErr)
			case "failed":
				repairErr = errors.New("mock later probe failed")
				nfr.hookProbeErr = repairErr
			case "canceled_before", "canceled_in_flight":
				var cancel context.CancelFunc
				ctx, cancel = context.WithCancel(ctx)
				defer cancel()
				if name == "canceled_before" {
					cancel()
					repairErr = context.Canceled
				} else {
					nfr.afterReconcile = cancel
				}
			case "closed":
				if err := r.Close(); err != nil {
					t.Fatal(err)
				}
			case "skipped_disable_failed":
				nfr.hookProbeErr = probeErr
				cfg.NetfilterMode = netfilterOff
				setErr = r.Set(cfg)
				if !errors.Is(setErr, probeErr) {
					t.Fatalf("disabling netfilter = %v, want %v", setErr, probeErr)
				}
				r.health.SetRouterHealth(setErr)
				nfr.hookProbeErr = nil
			}
			probes := nfr.hookProbeCalls
			if err := r.ReconcileSynologyNetfilter(ctx); !errors.Is(err, repairErr) {
				t.Fatalf("periodic repair = %v, want %v", err, repairErr)
			}
			switch name {
			case "canceled_before", "closed", "skipped_disable_failed", "skipped_nodivert":
				if got := nfr.hookProbeCalls; got != probes {
					t.Fatalf("skipped repair ran firewall probes: before %d, after %d", probes, got)
				}
			default:
				if nfr.hookProbeCalls <= probes {
					t.Fatal("periodic repair did not verify the firewall")
				}
			}
			if got := r.health.RouterHealth(); got != setErr {
				t.Fatalf("router health after periodic repair = %v, want %v", got, setErr)
			}
			if name == "canceled_in_flight" {
				nfr.afterReconcile = nil
				if err := r.ReconcileSynologyNetfilter(t.Context()); err != nil {
					t.Fatal(err)
				}
				if got := r.health.RouterHealth(); got != nil {
					t.Fatalf("router health after uncanceled verification = %v, want nil", got)
				}
			}
		})
	}
}

func TestSynologyNetfilterHealthLatePublicationPreservesNewerError(t *testing.T) {
	r, _, nfr := newSynologyHealthTestRouter(t)
	probeErr := errors.New("mock table changed during Set")
	nfr.hookProbeErr = probeErr
	setErr := r.Set(&Config{NetfilterMode: netfilterOn})
	if !errors.Is(setErr, probeErr) {
		t.Fatalf("Set error = %v, want %v", setErr, probeErr)
	}
	nfr.hookProbeErr = nil
	if err := r.ReconcileSynologyNetfilter(t.Context()); err != nil {
		t.Fatal(err)
	}
	newerErr := errors.New("mock newer router failure")
	r.health.SetRouterHealth(newerErr)
	r.health.SetRouterHealth(setErr)
	if got := r.health.RouterHealth(); got != newerErr {
		t.Fatalf("router health after delayed publication = %v, want %v", got, newerErr)
	}
}

func TestSynologyNetfilterHealthRecoversDockerWarning(t *testing.T) {
	tstest.AssertNotParallel(t)
	netmon.RegisterInterfaceGetter(func() ([]netmon.Interface, error) {
		return []netmon.Interface{{
			Interface: &net.Interface{Index: 1, Name: "docker0"},
			AltAddrs:  []net.Addr{},
		}}, nil
	})
	t.Cleanup(func() { netmon.RegisterInterfaceGetter(nil) })

	probeErr := errors.New("mock DSM table changed")
	routes := mustCIDRs("0.0.0.0/0")
	for _, tt := range []struct {
		name              string
		beforeAdvertising bool
		afterAdvertising  bool
		repair            string
	}{
		{name: "sets_on_recovered_advertisement", afterAdvertising: true, repair: "verified"},
		{name: "clears_on_recovered_withdrawal", beforeAdvertising: true, repair: "verified"},
		{name: "retains_on_failed_repair", beforeAdvertising: true, repair: "failed"},
		{name: "retains_on_canceled_verification", beforeAdvertising: true, repair: "canceled"},
		{name: "retains_on_skipped_repair", beforeAdvertising: true, repair: "skipped"},
		{name: "retains_on_superseded_config", beforeAdvertising: true, repair: "superseded"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			r, fake, nfr := newSynologyHealthTestRouter(t)
			cfg := &Config{NetfilterMode: netfilterOn, StatefulFiltering: true}
			if tt.beforeAdvertising {
				cfg.SubnetRoutes = routes
			}
			if err := r.Set(cfg); err != nil {
				t.Fatal(err)
			}
			hasWarning := func() bool { return r.health.IsUnhealthy(dockerStatefulFilteringWarnable) }
			if got := hasWarning(); got != tt.beforeAdvertising {
				t.Fatalf("warning after successful Set = %t, want %t", got, tt.beforeAdvertising)
			}

			cfg.SubnetRoutes = nil
			if tt.afterAdvertising {
				cfg.SubnetRoutes = routes
			}
			nfr.hookProbeErr = probeErr
			setErr := r.Set(cfg)
			if !errors.Is(setErr, probeErr) {
				t.Fatalf("Set error = %v, want %v", setErr, probeErr)
			}
			r.health.SetRouterHealth(setErr)
			if got := hasWarning(); got != tt.beforeAdvertising {
				t.Fatalf("warning after failed Set = %t, want %t", got, tt.beforeAdvertising)
			}

			ctx := t.Context()
			var repairErr error
			switch tt.repair {
			case "verified":
				// A repair must use the intent that was passed to Set.
				cfg.SubnetRoutes = routes
				if tt.afterAdvertising {
					cfg.SubnetRoutes = nil
				}
			case "failed":
				repairErr = probeErr
			case "canceled":
				var cancel context.CancelFunc
				ctx, cancel = context.WithCancel(ctx)
				defer cancel()
				nfr.afterReconcile = cancel
			case "skipped":
				cfg.NetfilterMode = netfilterOff
				setErr = r.Set(cfg)
				if !errors.Is(setErr, probeErr) {
					t.Fatalf("off Set error = %v, want %v", setErr, probeErr)
				}
				r.health.SetRouterHealth(setErr)
			case "superseded":
				fake.routeErr = errors.New("mock distinct routing error")
				cfg.Routes = mustCIDRs("192.0.2.0/24")
				setErr = r.Set(cfg)
				if !errors.Is(setErr, fake.routeErr) || !errors.Is(setErr, probeErr) {
					t.Fatalf("superseding Set error = %v, want route and firewall failures", setErr)
				}
				r.health.SetRouterHealth(setErr)
			}
			nfr.hookProbeErr = repairErr
			if err := r.ReconcileSynologyNetfilter(ctx); !errors.Is(err, repairErr) {
				t.Fatalf("periodic repair = %v, want %v", err, repairErr)
			}
			wantWarning := tt.beforeAdvertising
			if tt.repair == "verified" {
				wantWarning = tt.afterAdvertising
				setErr = nil
			}
			if got := r.health.RouterHealth(); got != setErr {
				t.Fatalf("router health after repair = %v, want %v", got, setErr)
			}
			if got := hasWarning(); got != wantWarning {
				t.Fatalf("Docker warning after repair = %t, want %t", got, wantWarning)
			}
		})
	}
}

type synologyHealthTestOS struct {
	*fakeOS
	routeErr error
}

func (o *synologyHealthTestOS) run(args ...string) error {
	if o.routeErr != nil && len(args) >= 3 && args[0] == "ip" && args[1] == "route" && args[2] == "add" {
		return o.routeErr
	}
	return o.fakeOS.run(args...)
}

type synologyHealthTestRunner struct {
	*fakeIPTablesRunner
	afterReconcile func()
}

func (n *synologyHealthTestRunner) ReconcileSynologyRules(cfg linuxfw.SynologyRuleConfig, prior *linuxfw.SynologyRuleConfig) error {
	err := n.fakeIPTablesRunner.ReconcileSynologyRules(cfg, prior)
	if n.afterReconcile != nil {
		n.afterReconcile()
	}
	return err
}

func newSynologyHealthTestRouter(t *testing.T) (*linuxRouter, *synologyHealthTestOS, *synologyHealthTestRunner) {
	t.Helper()
	tstest.Replace(t, &getDistroFunc, func() distro.Distro { return distro.Synology })
	tstest.Replace(t, &disableSrcValidMark, func() bool { return true })
	bus := eventbustest.NewBus(t)
	fake := &synologyHealthTestOS{fakeOS: NewFakeOS(t)}
	router, err := newUserspaceRouterAdvanced(t.Logf, "tailscale0", netmon.NewStatic(), fake, health.NewTracker(bus), bus)
	if err != nil {
		t.Fatal(err)
	}
	r := router.(*linuxRouter)
	nfr := &synologyHealthTestRunner{fakeIPTablesRunner: fake.nfr.(*fakeIPTablesRunner)}
	r.nfr = nfr
	r.interfaceV6Usable = func() bool { return true }
	if err := r.Up(); err != nil {
		t.Fatal(err)
	}
	return r, fake, nfr
}
