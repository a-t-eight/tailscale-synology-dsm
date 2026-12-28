// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

package synology

import (
	"os"
	"strings"
	"testing"

	"tailscale.com/version/mkversion"
)

func TestSynologyPackageRevision(t *testing.T) {
	if synologyPackageRevision != 3 {
		t.Fatalf("revision=%d, want 3", synologyPackageRevision)
	}
	version := testBuild().Version
	for dsm, want := range map[int]int64{70: 700106165, 72: 720106165} {
		got, err := synologyPackageBuildNumber(version, dsm, synologyPackageRevision)
		if err != nil || got != want {
			t.Errorf("DSM track %d build=(%d, %v), want (%d, nil)", dsm, got, err, want)
		}
	}
}

func TestDSM6StockBuildNumber(t *testing.T) {
	const want = 600106007
	got, err := synologyPackageBuildNumber(testBuild().Version, 60, synologyPackageRevision)
	if err != nil || got != want {
		t.Errorf("DSM track 60 build=(%d, %v), want (%d, nil)", got, err, want)
	}
}

func TestDSM7RevisionSlots(t *testing.T) {
	for _, dsm := range []int{70, 72} {
		bucket := int64(dsm)*10_000_000 + 106_000
		previous := bucket + 99
		for patch := range 100 {
			version := mkversion.VersionInfo{
				Major: 1, Minor: 106, Patch: patch,
				Synology: map[int]int64{dsm: bucket + int64(patch)},
			}
			for revision := 1; revision <= 9; revision++ {
				got, err := synologyPackageBuildNumber(version, dsm, revision)
				if err != nil || got != previous+1 {
					t.Fatalf("DSM track %d, patch %d, revision %d: build=(%d, %v), want (%d, nil)",
						dsm, patch, revision, got, err, previous+1)
				}
				previous = got
			}
		}
		if previous != bucket+999 {
			t.Fatalf("DSM track %d ended at %d, want %d", dsm, previous, bucket+999)
		}
	}
}

func TestDSM7BuildNumberBoundaries(t *testing.T) {
	for _, tt := range []struct {
		major, minor, patch int
		dsm, revision       int
		stock, want         int64
	}{
		{1, 0, 0, 70, 1, 700000000, 700000100},
		{1, 106, 7, 70, 9, 700106007, 700106171},
		{1, 106, 8, 70, 1, 700106008, 700106172},
		{1, 106, 99, 70, 9, 700106099, 700106999},
		{1, 108, 0, 70, 1, 700108000, 700108100},
		{10, 998, 99, 72, 9, 729998099, 729998999},
	} {
		version := mkversion.VersionInfo{
			Major: tt.major, Minor: tt.minor, Patch: tt.patch,
			Synology: map[int]int64{tt.dsm: tt.stock},
		}
		got, err := synologyPackageBuildNumber(version, tt.dsm, tt.revision)
		if err != nil || got != tt.want {
			t.Errorf("DSM track %d, Tailscale %d.%d.%d-r%d: build=(%d, %v), want (%d, nil)",
				tt.dsm, tt.major, tt.minor, tt.patch, tt.revision, got, err, tt.want)
		}
	}
}

func TestDSM7BuildNumberRejectsUnsupportedInputs(t *testing.T) {
	for _, tt := range []struct {
		name  string
		alter func(*mkversion.VersionInfo)
	}{
		{"major below range", func(v *mkversion.VersionInfo) { v.Major = 0 }},
		{"major above range", func(v *mkversion.VersionInfo) { v.Major = 11 }},
		{"negative minor", func(v *mkversion.VersionInfo) { v.Minor = -2 }},
		{"minor above range", func(v *mkversion.VersionInfo) { v.Minor = 1000 }},
		{"unstable minor", func(v *mkversion.VersionInfo) { v.Minor = 107 }},
		{"negative patch", func(v *mkversion.VersionInfo) { v.Patch = -1 }},
		{"patch above range", func(v *mkversion.VersionInfo) { v.Patch = 100 }},
	} {
		t.Run(tt.name, func(t *testing.T) {
			version := testBuild().Version
			tt.alter(&version)
			if _, err := synologyPackageBuildNumber(version, 70, 2); err == nil || !strings.Contains(err.Error(), "unsupported Tailscale version") {
				t.Fatalf("error=%v, want unsupported Tailscale version", err)
			}
		})
	}
	for _, revision := range []int{0, 10} {
		if _, err := synologyPackageBuildNumber(testBuild().Version, 70, revision); err == nil {
			t.Errorf("unsupported revision %d accepted", revision)
		}
	}
	if _, err := synologyPackageBuildNumber(testBuild().Version, 71, 2); err == nil {
		t.Error("unsupported DSM build track 71 accepted")
	}
	version := testBuild().Version
	delete(version.Synology, 72)
	if _, err := synologyPackageBuildNumber(version, 72, 2); err == nil {
		t.Error("missing stock build number accepted")
	}
}

func TestDSM7StockBuildNumberDriftPreventsSPK(t *testing.T) {
	build := testBuild()
	build.Version.Synology[70]++
	build.Out = t.TempDir()

	target := target{dsmMajorVersion: 7, filenameArch: "x86_64"}
	if _, err := target.buildSPK(build, nil); err == nil || !strings.Contains(err.Error(), "stock build number") {
		t.Fatalf("buildSPK error=%v, want stock build number mismatch", err)
	}
	entries, err := os.ReadDir(build.Out)
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 0 {
		t.Fatalf("drift left %d files in the output directory", len(entries))
	}
}
