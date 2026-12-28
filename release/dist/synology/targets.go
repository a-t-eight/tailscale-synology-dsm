// Copyright (c) Tailscale Inc & contributors
// SPDX-License-Identifier: BSD-3-Clause

package synology

import "tailscale.com/release/dist"

var v5Models = []string{
	"armv5",
	"88f6281",
	"88f6282",
}

var v7Models = []string{
	"armv7",
	"alpine",
	"armada370",
	"armada375",
	"armada38x",
	"armadaxp",
	"comcerto2k",
	"monaco",
}

// These models are actually armv7 under the hood, but with no hardware
// floating point. To the Go compiler, that means we previously treated
// them as GOARM=5 just to get softfloat, but nowadays we can do GOARM=7,softfloat.
var v7SoftModels = []string{
	"hi3535", // https://github.com/tailscale/tailscale/issues/6860
}

func Targets(forPackageCenter bool, signer dist.Signer) []dist.Target {
	var ret []dist.Target
	// This fork requires DSM 7.3. Retain the DSM 7 sideload track and
	// the DSM 7.2 track, which also supplies the Package Center reference.
	for _, dsmMinorVersion := range []int{0, 2} {
		if forPackageCenter && dsmMinorVersion == 0 {
			continue
		}
		ret = append(ret,
			&target{
				filenameArch:    "x86_64",
				dsmMajorVersion: 7,
				dsmMinorVersion: dsmMinorVersion,
				goenv: map[string]string{
					"GOOS":   "linux",
					"GOARCH": "amd64",
				},
				packageCenter: forPackageCenter,
				signer:        signer,
			},
			&target{
				filenameArch:    "i686",
				dsmMajorVersion: 7,
				dsmMinorVersion: dsmMinorVersion,
				goenv: map[string]string{
					"GOOS":   "linux",
					"GOARCH": "386",
				},
				packageCenter: forPackageCenter,
				signer:        signer,
			},
			&target{
				filenameArch:    "armv8",
				dsmMajorVersion: 7,
				dsmMinorVersion: dsmMinorVersion,
				goenv: map[string]string{
					"GOOS":   "linux",
					"GOARCH": "arm64",
				},
				packageCenter: forPackageCenter,
				signer:        signer,
			})

		// On older ARMv5 and ARMv7 platforms, synology used a whole
		// mess of SoC-specific target names, even though the packages
		// built for each are identical apart from metadata.
		for _, v5Arch := range v5Models {
			ret = append(ret, &target{
				filenameArch:    v5Arch,
				dsmMajorVersion: 7,
				dsmMinorVersion: dsmMinorVersion,
				goenv: map[string]string{
					"GOOS":   "linux",
					"GOARCH": "arm",
					"GOARM":  "5",
				},
				packageCenter: forPackageCenter,
				signer:        signer,
			})
		}
		for _, v7Arch := range v7Models {
			ret = append(ret, &target{
				filenameArch:    v7Arch,
				dsmMajorVersion: 7,
				dsmMinorVersion: dsmMinorVersion,
				goenv: map[string]string{
					"GOOS":   "linux",
					"GOARCH": "arm",
					"GOARM":  "7",
				},
				packageCenter: forPackageCenter,
				signer:        signer,
			})
		}
		for _, v7SoftArch := range v7SoftModels {
			ret = append(ret, &target{
				filenameArch:    v7SoftArch,
				dsmMajorVersion: 7,
				dsmMinorVersion: dsmMinorVersion,
				goenv: map[string]string{
					"GOOS":   "linux",
					"GOARCH": "arm",
					"GOARM":  "7,softfloat",
				},
				packageCenter: forPackageCenter,
				signer:        signer,
			})
		}
	}
	return ret
}
