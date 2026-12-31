// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

//go:build linux && !ts_omit_iptables

package linuxfw

import (
	"context"
	"errors"
	"os"
	"time"

	"tailscale.com/version/distro"
)

const (
	synologyStopStableFor  = 10 * time.Second
	synologyStopSampleWait = time.Second
	synologyStopMaxGap     = 3 * time.Second
	synologyStopDeadline   = 30 * time.Second
	synologyStopMinSamples = 1 + int(synologyStopStableFor/synologyStopSampleWait)
)

type synologyStopObservation struct {
	inventory synologyLegacyInventory
	tables    synologyStoppedSnapshot
	ipv6      bool
}

func (s synologyStopObservation) equal(other synologyStopObservation) bool {
	return s.ipv6 == other.ipv6 && s.inventory.equal(other.inventory) && s.tables.checkSame(other.tables) == nil
}

func (src synologyStoppedSource) cleanObservation(ipv6 bool) (synologyStopObservation, error) {
	inventory, err := src.inventory()
	if err != nil {
		return synologyStopObservation{}, err
	}
	if err := inventory.checkManagedStopProfile(ipv6); err != nil {
		return synologyStopObservation{}, err
	}
	tables, err := src.stableSnapshot(inventory)
	if err != nil {
		return synologyStopObservation{}, err
	}
	if err := tables.checkResidue(false); err != nil {
		return synologyStopObservation{}, err
	}
	return synologyStopObservation{inventory: inventory, tables: tables, ipv6: ipv6}, nil
}

// VerifySynologyNetfilterSettled verifies stopped DSM netfilter before a
// bootstrap privilege change. Each observation requires two matching legacy
// table reads. Comparing the parsed observations preserves policies, chains
// and rule order while ignoring traffic counters and save timestamps.
func VerifySynologyNetfilterSettled() error {
	if distro.Get() != distro.Synology {
		return errors.New("DSM legacy table verification requires Synology")
	}
	ctx, cancel := context.WithTimeout(context.Background(), synologyStopDeadline)
	defer cancel()

	src := synologyStoppedSource{
		inventory: readSynologyLegacyInventory,
		save: func(family int) (string, error) {
			readCtx, cancel := context.WithTimeout(ctx, 8*time.Second)
			defer cancel()
			return runSynologyLegacySave(readCtx, family, "/usr/bin/"+synologyLegacyFamilies[family].saver)
		},
	}
	return waitForSynologyNetfilterSettled(ctx, func() (synologyStopObservation, error) {
		_, err := os.Stat("/proc/net/if_inet6")
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return synologyStopObservation{}, errors.New("cannot determine DSM IPv6 inventory availability")
		}
		return src.cleanObservation(err == nil)
	})
}

func waitForSynologyNetfilterSettled(ctx context.Context, observe func() (synologyStopObservation, error)) error {
	var previous synologyStopObservation
	var last, stableSince time.Time
	samples := 0
	deadline, _ := ctx.Deadline()

	for ctx.Err() == nil {
		start := time.Now()
		if !start.Before(deadline) {
			break
		}
		current, err := observe()
		if err != nil {
			return err
		}
		finished := time.Now()
		if ctx.Err() != nil || !finished.Before(deadline) {
			break
		}
		if last.IsZero() || finished.Sub(last) > synologyStopMaxGap || !current.equal(previous) {
			stableSince = finished
			samples = 1
		} else {
			samples++
			// Require the final complete observation to begin after the
			// minimum window, with regular observations in between.
			if samples >= synologyStopMinSamples && start.Sub(stableSince) >= synologyStopStableFor {
				return nil
			}
		}
		previous, last = current, finished

		timer := time.NewTimer(synologyStopSampleWait)
		select {
		case <-ctx.Done():
			timer.Stop()
		case <-timer.C:
		}
	}
	return errors.New("DSM legacy tables did not settle before verification deadline")
}
