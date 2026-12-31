// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

package main

import (
	"io"
	"os"
	"strings"

	"tailscale.com/version/distro"
)

const (
	synologyNetfilterStopFlag   = "--verify-synology-netfilter-stopped"
	synologyNetfilterSettleFlag = "--verify-synology-netfilter-settled"
)

// Set only in builds with the Synology iptables verifier.
var verifySynologyNetfilterStopped func(settled bool) error

func isSynologyRoot() bool {
	return os.Geteuid() == 0 && distro.Get() == distro.Synology
}

// verifySynologyNetfilterStopCommand handles the private DSM package stop
// probe before normal daemon options or cleanup are processed.
func verifySynologyNetfilterStopCommand(argv []string, stdout, stderr io.Writer, permitted func() bool, verify func(settled bool) error) (handled bool, exitCode int) {
	for _, arg := range argv {
		name, _, _ := strings.Cut(arg, "=")
		var expectedArg, verdict string
		switch name {
		case synologyNetfilterStopFlag, strings.TrimPrefix(synologyNetfilterStopFlag, "-"):
			expectedArg, verdict = synologyNetfilterStopFlag, "clean"
		case synologyNetfilterSettleFlag, strings.TrimPrefix(synologyNetfilterSettleFlag, "-"):
			expectedArg, verdict = synologyNetfilterSettleFlag, "settled"
		default:
			continue
		}

		// Reserve the option even when mixed with other arguments or
		// unavailable. Only the exact standalone invocation may verify.
		if len(argv) == 1 && arg == expectedArg && verify != nil && permitted() && verify(expectedArg == synologyNetfilterSettleFlag) == nil {
			output := "synology-netfilter-stopped: " + verdict + "\n"
			if n, err := io.WriteString(stdout, output); err == nil && n == len(output) {
				return true, 0
			}
		}
		io.WriteString(stderr, "synology-netfilter-stopped: incomplete\n")
		return true, 1
	}
	return false, 0
}
