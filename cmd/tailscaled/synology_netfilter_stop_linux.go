// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

//go:build !android && !ts_omit_iptables && !ts_omit_synology

package main

import "tailscale.com/util/linuxfw"

func init() {
	verifySynologyNetfilterStopped = func(settled bool) error {
		if settled {
			return linuxfw.VerifySynologyNetfilterSettled()
		}
		return linuxfw.VerifySynologyNetfilterStopped()
	}
}
