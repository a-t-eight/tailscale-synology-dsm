// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

//go:build linux && !ts_omit_iptables

package linuxfw

import (
	"context"
	"fmt"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

func TestSynologyNetfilterSettled(t *testing.T) {
	for _, tt := range []struct {
		name            string
		change          string
		firstChange     int
		lastChange      int
		longObservation int
		wantCalls       int
		wantDuration    time.Duration
		wantErr         string
	}{
		{
			name: "counter_and_timestamp_changes", wantCalls: 11, wantDuration: 10 * time.Second,
		},
		{
			name: "late_IPv6_policy_change", change: "policy", firstChange: 8,
			wantCalls: 18, wantDuration: 17 * time.Second,
		},
		{
			name: "temporary_change_between_the_old_two_samples", change: "order", firstChange: 4, lastChange: 4,
			wantCalls: 15, wantDuration: 14 * time.Second,
		},
		{
			name: "foreign_chain_declaration", change: "declaration", firstChange: 4,
			wantCalls: 14, wantDuration: 13 * time.Second,
		},
		{
			name: "active_table_inventory_change", change: "table", firstChange: 4,
			wantCalls: 14, wantDuration: 13 * time.Second,
		},
		{
			name: "cadence_interruption", longObservation: 10, wantCalls: 20, wantDuration: 23 * time.Second,
		},
		{
			name: "clean_churn_until_deadline", change: "churn", wantCalls: 30, wantDuration: 30 * time.Second,
			wantErr: "did not settle",
		},
		{
			name: "residue_after_old_settling_delay", change: "residue", firstChange: 8,
			wantCalls: 8, wantDuration: 7 * time.Second, wantErr: "Tailscale chain declaration remains",
		},
		{
			name: "invalid_observation", change: "malformed", firstChange: 8,
			wantCalls: 8, wantDuration: 7 * time.Second, wantErr: "malformed or incomplete",
		},
		{
			name: "provider_diagnostic", change: "provider", firstChange: 8,
			wantCalls: 8, wantDuration: 7 * time.Second, wantErr: "cannot read synthetic provider",
		},
	} {
		t.Run(tt.name, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				start := time.Now()
				ctx, cancel := context.WithTimeout(context.Background(), synologyStopDeadline)
				defer cancel()

				calls := 0
				err := waitForSynologyNetfilterSettled(ctx, func() (synologyStopObservation, error) {
					calls++
					if calls == tt.longObservation {
						time.Sleep(4 * time.Second)
					}
					var change string
					if tt.change == "churn" {
						if calls%2 == 0 {
							change = "policy"
						}
					} else if calls >= tt.firstChange && (tt.lastChange == 0 || calls <= tt.lastChange) {
						change = tt.change
					}
					return syntheticSynologyStopObservation(calls, change)
				})
				if tt.wantErr == "" && err != nil || tt.wantErr != "" && (err == nil || !strings.Contains(err.Error(), tt.wantErr)) {
					t.Errorf("verify: got %v, want error containing %q", err, tt.wantErr)
				}
				if elapsed := time.Since(start); calls != tt.wantCalls || elapsed != tt.wantDuration {
					t.Errorf("verify: got %d observations in %v, want %d in %v", calls, elapsed, tt.wantCalls, tt.wantDuration)
				}
			})
		})
	}
}

func syntheticSynologyStopObservation(sample int, change string) (synologyStopObservation, error) {
	inventory := synologyLegacyInventory{
		{"filter": true, "nat": true, "mangle": true},
		{"filter": true, "mangle": true},
	}
	const acceptRules = "-A INPUT -p tcp -j ACCEPT\n-A INPUT -p udp -j DROP\n"
	filter := synologyFilterPolicies + acceptRules
	switch change {
	case "policy":
		filter = strings.Replace(filter, "-P FORWARD ACCEPT", "-P FORWARD DROP", 1)
	case "order":
		filter = synologyFilterPolicies + "-A INPUT -p udp -j DROP\n-A INPUT -p tcp -j ACCEPT\n"
	case "declaration":
		filter += "-N FOREIGN\n"
	case "table":
		inventory[1]["raw"] = true
	case "residue":
		filter += "-N ts-input\n"
	}

	tick := sample * 2
	src := synologyStoppedSource{
		inventory: func() (synologyLegacyInventory, error) { return inventory, nil },
		save: func(family int) (string, error) {
			tick++
			switch family {
			case 0:
				return syntheticSave(0, "filter", stopFilter, tick) +
					syntheticSave(0, "nat", stopNAT, tick) +
					syntheticSave(0, "mangle", stopMangle, tick), nil
			case 1:
				if change == "provider" {
					return "", fmt.Errorf("cannot read synthetic provider")
				}
				out := syntheticSave(1, "filter", filter, tick) + syntheticSave(1, "mangle", stopMangle, tick)
				if change == "table" {
					out += syntheticSave(1, "raw", stopRaw, tick)
				}
				if change == "malformed" {
					out = strings.TrimSuffix(out, "\n")
				}
				return out, nil
			default:
				panic("unexpected address family")
			}
		},
	}
	return src.cleanObservation(true)
}
