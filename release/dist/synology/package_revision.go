// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

package synology

import (
	"fmt"

	"tailscale.com/version/mkversion"
)

const synologyPackageRevision = 5

func synologyPackageBuildNumber(v mkversion.VersionInfo, dsmVersion, revision int) (int64, error) {
	stock := v.Synology[dsmVersion]
	if dsmVersion == 60 {
		return stock, nil
	}
	if dsmVersion != 70 && dsmVersion != 72 {
		return 0, fmt.Errorf("unsupported Synology DSM build track %d", dsmVersion)
	}
	if v.Major < 1 || v.Major > 10 || v.Minor < 0 || v.Minor > 999 || v.Minor%2 != 0 || v.Patch < 0 || v.Patch > 99 {
		return 0, fmt.Errorf("unsupported Tailscale version %d.%d.%d for Synology package numbering", v.Major, v.Minor, v.Patch)
	}
	if revision < 1 || revision > 9 {
		return 0, fmt.Errorf("unsupported Synology package revision %d", revision)
	}

	// Reserve suffixes 000–099 for stock packages and 100–999 for
	// downstream packages. Check the stock mapping before reusing its prefix.
	prefix := int64(dsmVersion)*10_000_000 + int64(v.Major-1)*1_000_000 + int64(v.Minor)*1_000
	expectedStock := prefix + int64(v.Patch)
	if stock != expectedStock {
		return 0, fmt.Errorf("Synology DSM track %d stock build number is %d, expected %d", dsmVersion, stock, expectedStock)
	}
	return prefix + int64(100+9*v.Patch+revision-1), nil
}
