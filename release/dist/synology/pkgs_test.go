// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

package synology

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"tailscale.com/release/dist"
	"tailscale.com/version/mkversion"
)

type testTarMember struct {
	name string
	mode int64
	data []byte
	kind byte
}

func writeTestInnerPackage(t *testing.T, members ...testTarMember) string {
	t.Helper()

	path := filepath.Join(t.TempDir(), "package.tgz")
	file, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	gzipWriter := gzip.NewWriter(file)
	tarWriter := tar.NewWriter(gzipWriter)

	for _, member := range members {
		header := &tar.Header{
			Name:     member.name,
			Mode:     member.mode,
			Size:     int64(len(member.data)),
			Typeflag: member.kind,
		}
		if header.Typeflag == 0 {
			header.Typeflag = tar.TypeReg
		}
		if err := tarWriter.WriteHeader(header); err != nil {
			t.Fatal(err)
		}
		if header.Typeflag == tar.TypeReg {
			if _, err := tarWriter.Write(member.data); err != nil {
				t.Fatal(err)
			}
		}
	}

	if err := tarWriter.Close(); err != nil {
		t.Fatal(err)
	}
	if err := gzipWriter.Close(); err != nil {
		t.Fatal(err)
	}
	if err := file.Close(); err != nil {
		t.Fatal(err)
	}

	return path
}

func manifestLine(mode int64, path string, data []byte) string {
	return fmt.Sprintf("file %04o %x %s", mode, sha256.Sum256(data), path)
}

func TestRootPayloadManifestIsCompleteAndDeterministic(t *testing.T) {
	tailscaled := []byte("synthetic tailscaled\n")
	config := []byte("synthetic config\n")
	inner := writeTestInnerPackage(t,
		testTarMember{name: "ui/config", mode: 0644, data: config},
		testTarMember{name: "bin/tailscaled", mode: 0755, data: tailscaled},
	)

	manifest, err := buildRootPayloadManifest(inner, 7, "privilege-dsm7")
	if err != nil {
		t.Fatal(err)
	}
	text := string(manifest)

	if !strings.HasPrefix(text, rootPayloadManifestHeader+"\n") {
		t.Fatalf("manifest header missing:\n%s", text)
	}
	for _, want := range []string{
		manifestLine(0755, "target/bin/tailscaled", tailscaled),
		manifestLine(0644, "target/ui/config", config),
		" scripts/start-stop-status",
		" scripts/tailscale-synology-bootstrap",
		" scripts/tailscale-netfilter-reconciler",
		" conf/PKG_DEPS",
		" conf/privilege.bootstrap-package",
		" conf/privilege.bootstrap-root",
	} {
		if !strings.Contains(text, want) {
			t.Fatalf("manifest missing %q:\n%s", want, text)
		}
	}

	lines := strings.Split(strings.TrimSpace(text), "\n")
	for index := 2; index < len(lines); index++ {
		previousPath := strings.Fields(lines[index-1])[3]
		currentPath := strings.Fields(lines[index])[3]
		if previousPath >= currentPath {
			t.Fatalf("manifest paths are not strictly sorted at %q then %q", previousPath, currentPath)
		}
	}
}

func TestRootPayloadManifestRejectsUnsafeInnerMembers(t *testing.T) {
	tests := map[string][]testTarMember{
		"parent traversal": {
			{name: "../escape", mode: 0755, data: []byte("unsafe\n")},
		},
		"absolute path": {
			{name: "/bin/escape", mode: 0755, data: []byte("unsafe\n")},
		},
		"non-normal path": {
			{name: "bin/../escape", mode: 0755, data: []byte("unsafe\n")},
		},
		"symbolic link": {
			{name: "bin/link", mode: 0755, kind: tar.TypeSymlink},
		},
		"fifo": {
			{name: "bin/fifo", mode: 0755, kind: tar.TypeFifo},
		},
		"duplicate": {
			{name: "bin/tailscale", mode: 0755, data: []byte("first\n")},
			{name: "bin/tailscale", mode: 0755, data: []byte("second\n")},
		},
	}

	for name, members := range tests {
		t.Run(name, func(t *testing.T) {
			inner := writeTestInnerPackage(t, members...)
			if _, err := buildRootPayloadManifest(inner, 7, "privilege-dsm7"); err == nil {
				t.Fatal("unsafe inner package member was accepted")
			}
		})
	}
}

func TestDSM7SPKContainsRootControlManifest(t *testing.T) {
	innerPath := writeTestInnerPackage(t,
		testTarMember{name: "bin/tailscale", mode: 0755, data: []byte("cli\n")},
		testTarMember{name: "bin/tailscaled", mode: 0755, data: []byte("daemon\n")},
	)
	build := testBuild()
	build.Out = t.TempDir()

	files, err := (&target{filenameArch: "x86_64", dsmMajorVersion: 7}).buildSPK(
		build,
		&innerPkg{path: innerPath},
	)
	if err != nil {
		t.Fatal(err)
	}

	archive, err := os.Open(files[0])
	if err != nil {
		t.Fatal(err)
	}
	defer archive.Close()

	wanted := map[string]bool{
		"conf/root-control/":         false,
		"conf/root-payload.manifest": false,
	}
	reader := tar.NewReader(archive)
	for {
		header, err := reader.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			t.Fatal(err)
		}
		if _, ok := wanted[header.Name]; ok {
			wanted[header.Name] = true
		}
	}
	for name, found := range wanted {
		if !found {
			t.Fatalf("SPK missing %s", name)
		}
	}
}

func TestDSM7PackageModeTemplateMatchesActivePrivilege(t *testing.T) {
	innerPath := writeTestInnerPackage(t,
		testTarMember{name: "bin/tailscale", mode: 0755, data: []byte("cli\n")},
		testTarMember{name: "bin/tailscaled", mode: 0755, data: []byte("daemon\n")},
	)
	tests := []struct {
		name   string
		target target
	}{
		{"sideload", target{filenameArch: "x86_64", dsmMajorVersion: 7}},
		{"package-center", target{filenameArch: "x86_64", dsmMajorVersion: 7, dsmMinorVersion: 2, packageCenter: true}},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			build := testBuild()
			build.Out = t.TempDir()
			files, err := test.target.buildSPK(build, &innerPkg{path: innerPath})
			if err != nil {
				t.Fatal(err)
			}

			archive, err := os.Open(files[0])
			if err != nil {
				t.Fatal(err)
			}
			defer archive.Close()

			members := map[string][]byte{}
			reader := tar.NewReader(archive)
			for {
				header, err := reader.Next()
				if err == io.EOF {
					break
				}
				if err != nil {
					t.Fatal(err)
				}
				switch header.Name {
				case "conf/privilege", "conf/privilege.bootstrap-package", "conf/root-payload.manifest":
					members[header.Name], err = io.ReadAll(reader)
					if err != nil {
						t.Fatal(err)
					}
				}
			}

			active := members["conf/privilege"]
			safe := members["conf/privilege.bootstrap-package"]
			if !bytes.Equal(active, safe) {
				t.Fatal("active package privilege differs from immutable safe template")
			}
			wantRecord := manifestLine(0644, "conf/privilege.bootstrap-package", safe)
			if !strings.Contains(string(members["conf/root-payload.manifest"]), wantRecord+"\n") {
				t.Fatalf("root payload manifest does not authenticate selected safe template: %s", wantRecord)
			}
		})
	}
}

func TestDSM7InnerStaticEntriesIncludeBootstrap(t *testing.T) {
	var buf bytes.Buffer
	tw := tar.NewWriter(&buf)
	if err := writeTar(tw, time.Unix(0, 0), innerPackageStaticEntries(7)...); err != nil {
		t.Fatal(err)
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}

	want, err := files.ReadFile("files/scripts/tailscale-synology-bootstrap")
	if err != nil {
		t.Fatal(err)
	}

	tr := tar.NewReader(bytes.NewReader(buf.Bytes()))
	for {
		hdr, err := tr.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			t.Fatal(err)
		}
		if hdr.Name != "bin/tailscale-synology-bootstrap" {
			continue
		}
		if got := hdr.FileInfo().Mode().Perm(); got != 0755 {
			t.Fatalf("bootstrap mode=%#o, want 0755", got)
		}
		got, err := io.ReadAll(tr)
		if err != nil {
			t.Fatal(err)
		}
		if !bytes.Equal(got, want) {
			t.Fatal("inner bootstrap content differs from canonical script source")
		}
		return
	}

	t.Fatal("inner package entries do not contain bin/tailscale-synology-bootstrap")
}

func TestDSM7BootstrapIntegrationMetadata(t *testing.T) {
	resourceBytes, err := files.ReadFile("files/resource")
	if err != nil {
		t.Fatal(err)
	}
	var resource struct {
		UsrLocalLinker struct {
			Bin []string `json:"bin"`
		} `json:"usr-local-linker"`
	}
	if err := json.Unmarshal(resourceBytes, &resource); err != nil {
		t.Fatal(err)
	}
	if !containsString(resource.UsrLocalLinker.Bin, "bin/tailscale-synology-bootstrap") {
		t.Fatalf("usr-local-linker bin=%q, missing bootstrap", resource.UsrLocalLinker.Bin)
	}

	for _, test := range []struct {
		name          string
		wantToolPaths []string
	}{
		{name: "privilege-dsm7"},
		{
			name:          "privilege-dsm7.for-package-center",
			wantToolPaths: []string{"bin/tailscaled"},
		},
	} {
		privilegeBytes, err := files.ReadFile("files/" + test.name)
		if err != nil {
			t.Fatal(err)
		}
		var privilege struct {
			Tool []struct {
				Relpath string `json:"relpath"`
			} `json:"tool"`
		}
		if err := json.Unmarshal(privilegeBytes, &privilege); err != nil {
			t.Fatal(err)
		}
		var gotToolPaths []string
		for _, tool := range privilege.Tool {
			gotToolPaths = append(gotToolPaths, tool.Relpath)
		}
		if strings.Join(gotToolPaths, "\n") != strings.Join(test.wantToolPaths, "\n") {
			t.Fatalf("%s tool paths=%q, want %q", test.name, gotToolPaths, test.wantToolPaths)
		}
	}
}

func containsString(values []string, want string) bool {
	for _, value := range values {
		if value == want {
			return true
		}
	}
	return false
}

func testBuild() *dist.Build {
	return &dist.Build{Version: mkversion.VersionInfo{
		Short: "1.106.7",
		Synology: map[int]int64{
			60: 600106007,
			70: 700106007,
			72: 720106007,
		},
	}}
}

func TestSynologyPackageRevision(t *testing.T) {
	if synologyPackageRevision != 1 {
		t.Fatalf("revision=%d, want 1", synologyPackageRevision)
	}
	for base, want := range map[int64]int64{
		600106007: 600106007,
		700106007: 700106007,
		720106007: 720106007,
	} {
		if got := synologyPackageBuildNumber(base); got != want {
			t.Fatalf("build(%d)=%d, want %d", base, got, want)
		}
		if want <= base/10_000_000*10_000_000+98_098 {
			t.Fatalf("v1.106.7 build %d did not advance past v1.98.9-r3", want)
		}
	}
}

func TestDSM7Info(t *testing.T) {
	tests := []struct {
		name   string
		target target
		want   string
	}{
		{"sideload", target{dsmMajorVersion: 7}, `version="1.106.7-700106007"`},
		{"package-center", target{dsmMajorVersion: 7, dsmMinorVersion: 2, packageCenter: true}, `version="1.106.7-720106007"`},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			info := string(tt.target.mkInfo(testBuild(), 0))
			for _, want := range []string{tt.want, `os_min_ver="7.3-86009"`} {
				if !strings.Contains(info, want+"\n") {
					t.Fatalf("INFO missing %q:\n%s", want, info)
				}
			}
			if strings.Contains(info, "os_max_ver=") {
				t.Fatalf("INFO must omit os_max_ver:\n%s", info)
			}
		})
	}
}

func TestDSM7SPKFilenames(t *testing.T) {
	tests := []struct {
		name   string
		target target
		want   string
	}{
		{
			"sideload",
			target{filenameArch: "x86_64", dsmMajorVersion: 7},
			"tailscale-x86_64-1.106.7-700106007-dsm7.spk",
		},
		{
			"package-center",
			target{filenameArch: "x86_64", dsmMajorVersion: 7, dsmMinorVersion: 2, packageCenter: true},
			"tailscale-x86_64-1.106.7-720106007-dsm7-2.spk",
		},
	}
	previousLogOutput := log.Writer()
	t.Cleanup(func() { log.SetOutput(previousLogOutput) })
	innerPath := writeTestInnerPackage(t,
		testTarMember{name: "bin/tailscale", mode: 0755, data: []byte("cli\n")},
	)
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			var logOutput bytes.Buffer
			log.SetOutput(&logOutput)

			build := testBuild()
			build.Out = filepath.Join(t.TempDir(), "missing")
			_, err := tt.target.buildSPK(build, &innerPkg{path: innerPath})
			if !os.IsNotExist(err) {
				t.Fatalf("buildSPK error=%v, want missing-output-directory error", err)
			}
			if !strings.Contains(logOutput.String(), tt.want) {
				t.Fatalf("buildSPK log missing filename %q: %s", tt.want, logOutput.String())
			}
			if _, err := os.Stat(filepath.Join(build.Out, tt.want)); !os.IsNotExist(err) {
				t.Fatalf("buildSPK unexpectedly created %q: %v", tt.want, err)
			}
		})
	}
}

func TestLegacyDSMInfoRanges(t *testing.T) {
	tests := []struct {
		name        string
		target      target
		wantMin     string
		wantMax     string
		wantVersion string
	}{
		{
			name:        "dsm6-package-center",
			target:      target{dsmMajorVersion: 6, packageCenter: true},
			wantMin:     `os_min_ver="6.0.1-7445"`,
			wantMax:     `os_max_ver="7.0-40000"`,
			wantVersion: `version="1.106.7-600106007"`,
		},
		{
			name:        "dsm7-package-center",
			target:      target{dsmMajorVersion: 7, packageCenter: true},
			wantMin:     `os_min_ver="7.0-40000"`,
			wantMax:     `os_max_ver="7.2-60000"`,
			wantVersion: `version="1.106.7-700106007"`,
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			info := string(tt.target.mkInfo(testBuild(), 0))
			for prefix, want := range map[string]string{
				"os_min_ver=": tt.wantMin,
				"os_max_ver=": tt.wantMax,
				"version=":    tt.wantVersion,
			} {
				var matches []string
				for _, line := range strings.Split(info, "\n") {
					if strings.HasPrefix(line, prefix) {
						matches = append(matches, line)
					}
				}
				if len(matches) != 1 || matches[0] != want {
					t.Fatalf("INFO %s entries=%q, want [%q]:\n%s", prefix, matches, want, info)
				}
			}
		})
	}
}

func TestR2PKGDeps(t *testing.T) {
	got, err := files.ReadFile("files/PKG_DEPS")
	if err != nil {
		t.Fatal(err)
	}
	want := "[iptables-netfilter-extensions]\n" +
		"pkg_min_ver=1.1.0-2\n" +
		"os_min_ver=7.3-86009\n"
	if string(got) != want {
		t.Fatalf("PKG_DEPS mismatch\n got: %q\nwant: %q", got, want)
	}
	if strings.Contains(string(got), "tailscale-netfilter-modules") {
		t.Fatal("old dependency remains")
	}
}
