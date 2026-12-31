// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

package main

import (
	"bytes"
	"errors"
	"io"
	"os"
	"runtime"
	"slices"
	"testing"

	"tailscale.com/feature/buildfeatures"
	"tailscale.com/tstest"
)

func TestSynologyNetfilterStopCommand(t *testing.T) {
	const flag = "--verify-synology-netfilter-stopped"
	const settleFlag = "--verify-synology-netfilter-settled"
	const clean = "synology-netfilter-stopped: clean\n"
	const settled = "synology-netfilter-stopped: settled\n"
	const incomplete = "synology-netfilter-stopped: incomplete\n"
	secretErr := errors.New("synthetic firewall details")

	for _, tt := range []struct {
		name        string
		argv        []string
		denied      bool
		unavailable bool
		verifyErr   error
		stdoutErr   bool
		wantHandled bool
		wantCode    int
		wantPermit  int
		wantVerify  int
		wantSettled bool
		wantStdout  string
		wantStderr  string
	}{
		{
			name: "ordinary_daemon_flags",
			argv: []string{"--cleanup"},
		},
		{
			name: "clean", argv: []string{flag},
			wantHandled: true, wantPermit: 1, wantVerify: 1, wantStdout: clean,
		},
		{
			name: "settled", argv: []string{settleFlag},
			wantHandled: true, wantPermit: 1, wantVerify: 1, wantSettled: true, wantStdout: settled,
		},
		{
			name: "unsettled", argv: []string{settleFlag}, verifyErr: secretErr,
			wantHandled: true, wantCode: 1, wantPermit: 1, wantVerify: 1, wantSettled: true, wantStderr: incomplete,
		},
		{
			name: "settled_without_authorization", argv: []string{settleFlag}, denied: true,
			wantHandled: true, wantCode: 1, wantPermit: 1, wantStderr: incomplete,
		},
		{
			name: "settled_without_verifier", argv: []string{settleFlag}, unavailable: true,
			wantHandled: true, wantCode: 1, wantStderr: incomplete,
		},
		{
			name: "settled_with_inline_value", argv: []string{settleFlag + "=1"},
			wantHandled: true, wantCode: 1, wantStderr: incomplete,
		},
		{
			name: "settled_with_single_dash", argv: []string{"-verify-synology-netfilter-settled"},
			wantHandled: true, wantCode: 1, wantStderr: incomplete,
		},
		{
			name: "both_verification_flags", argv: []string{flag, settleFlag},
			wantHandled: true, wantCode: 1, wantStderr: incomplete,
		},
		{
			name: "incomplete", argv: []string{flag}, verifyErr: secretErr,
			wantHandled: true, wantCode: 1, wantPermit: 1, wantVerify: 1, wantStderr: incomplete,
		},
		{
			name: "non_DSM_or_non_root", argv: []string{flag}, denied: true,
			wantHandled: true, wantCode: 1, wantPermit: 1, wantStderr: incomplete,
		},
		{
			name: "unavailable", argv: []string{flag}, unavailable: true,
			wantHandled: true, wantCode: 1, wantStderr: incomplete,
		},
		{
			name: "following_cleanup_flag", argv: []string{"--cleanup", flag},
			wantHandled: true, wantCode: 1, wantStderr: incomplete,
		},
		{
			name: "preceding_cleanup_flag", argv: []string{flag, "--cleanup"},
			wantHandled: true, wantCode: 1, wantStderr: incomplete,
		},
		{
			name: "inline_argument", argv: []string{"--cleanup", flag + "=synthetic"},
			wantHandled: true, wantCode: 1, wantStderr: incomplete,
		},
		{
			name: "single_dash", argv: []string{"-verify-synology-netfilter-stopped"},
			wantHandled: true, wantCode: 1, wantStderr: incomplete,
		},
		{
			name: "following_separator", argv: []string{"--cleanup", "--", flag},
			wantHandled: true, wantCode: 1, wantStderr: incomplete,
		},
		{
			name: "cannot_write_status", argv: []string{flag}, stdoutErr: true,
			wantHandled: true, wantCode: 1, wantPermit: 1, wantVerify: 1, wantStderr: incomplete,
		},
	} {
		t.Run(tt.name, func(t *testing.T) {
			var stdout, stderr bytes.Buffer
			var out io.Writer = &stdout
			if tt.stdoutErr {
				out = errorWriter{}
			}

			var permitCalls, verifyCalls int
			permitted := func() bool {
				permitCalls++
				return !tt.denied
			}
			verify := func(settled bool) error {
				if settled != tt.wantSettled {
					t.Errorf("verifier called with settled=%v, want %v", settled, tt.wantSettled)
				}
				verifyCalls++
				return tt.verifyErr
			}
			if tt.unavailable {
				verify = nil
			}

			handled, code := verifySynologyNetfilterStopCommand(tt.argv, out, &stderr, permitted, verify)
			if handled != tt.wantHandled || code != tt.wantCode {
				t.Errorf("got handled=%v, code=%d, want handled=%v, code=%d", handled, code, tt.wantHandled, tt.wantCode)
			}
			if permitCalls != tt.wantPermit || verifyCalls != tt.wantVerify {
				t.Errorf("got permit calls=%d, verify calls=%d, want %d, %d", permitCalls, verifyCalls, tt.wantPermit, tt.wantVerify)
			}
			if stdout.String() != tt.wantStdout || stderr.String() != tt.wantStderr {
				t.Errorf("got stdout=%q, stderr=%q, want %q, %q", &stdout, &stderr, tt.wantStdout, tt.wantStderr)
			}
		})
	}
}

type errorWriter struct{}

func (errorWriter) Write([]byte) (int, error) {
	return 0, errors.New("synthetic output error")
}

func TestSynologyNetfilterStopVerifierBuildAvailability(t *testing.T) {
	want := runtime.GOOS == "linux" && buildfeatures.HasIPTables && buildfeatures.HasSynology
	if got := verifySynologyNetfilterStopped != nil; got != want {
		t.Fatalf("verifier linked = %v, want %v", got, want)
	}
	if !want {
		var stdout, stderr bytes.Buffer
		permitted := func() bool {
			t.Fatal("unavailable verifier should exit before the privilege check")
			return false
		}
		handled, code := verifySynologyNetfilterStopCommand(
			[]string{"--verify-synology-netfilter-stopped"}, &stdout, &stderr, permitted, verifySynologyNetfilterStopped,
		)
		if !handled || code != 1 || stdout.Len() != 0 || stderr.String() != "synology-netfilter-stopped: incomplete\n" {
			t.Errorf("omitted verifier: got handled=%v, code=%d, stdout=%q, stderr=%q", handled, code, &stdout, &stderr)
		}
	}
}

func TestSynologyNetfilterStopCommandPreservesCLIArguments(t *testing.T) {
	for _, tt := range []struct {
		name     string
		binary   string
		forceCLI string
	}{
		{name: "CLI_basename", binary: "tailscale"},
		{name: "forced_CLI", binary: "tailscaled", forceCLI: "true"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			t.Setenv("TS_BE_CLI", tt.forceCLI)
			want := []string{"ssh", "synthetic-host", "--", "--verify-synology-netfilter-stopped", "--verify-synology-netfilter-settled"}
			tstest.Replace(t, &os.Args, append([]string{tt.binary}, want...))
			var got []string
			tstest.Replace(t, &beCLI, func() { got = os.Args[1:] })

			main()

			if !slices.Equal(got, want) {
				t.Errorf("CLI arguments = %q, want %q", got, want)
			}
		})
	}
}
