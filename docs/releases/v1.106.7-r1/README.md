# Tailscale Synology DSM v1.106.7-r1 candidate

Status: **Unaccepted. DSM hardware validation pending.**

| Field | Candidate identity |
| --- | --- |
| Upstream Tailscale tag | `v1.106.7` |
| Upstream tag object | `6e0a772fa5d9d98389f6d118a464d6e7a571eb9d` |
| Upstream commit | `d2641f8fb86254fe12d145ff57e6846603ef0257` |
| Source commit | `ed24adec8fda1f8381b26209d8bffc3de54b467a` |
| Source tree | `e60b83eb5bac806ccec43d6a3dc9fca2f4289ba0` |
| Work branch | `work/v1.106.7-r1-synology` |
| Intended release branch | `release/v1.106.7-r1-synology` |
| Intended signed release tag | `release/synology-v1.106.7-r1` |
| Architecture | `x86_64` |
| Minimum DSM version | `7.3-86009` |
| Package dependency | `iptables-netfilter-extensions >= 1.1.0-2` |

The official Git reference agrees with the pinned tag object and commit.
The upstream tag signature was unverified. All 5 downstream commits
passed the control branch's pinned SSH signature and matching sign-off checks.

## Packages

| Role | File | SHA-256 |
| --- | --- | --- |
| Sideload candidate | `tailscale-x86_64-1.106.7-700106007-dsm7.spk` | `4cecede7c17aab7410eac216df2f10ce301df7c0c6f24c082951f6ec2269c5be` |
| Package Center reference | `tailscale-x86_64-1.106.7-720106007-dsm7-2.spk` | `80bf37252c81ca67f8abd73f623ec48c6b8e05e3579dac767ce603a1e67de397` |

Two runs in the same build environment produced byte-identical copies of
each package variant. Static validation independently checked package
checksums, version and DSM metadata, the dependency floor, lifecycle scripts,
the inner payload and the root payload manifest for each role. Both packaged
binaries reported the candidate source commit. Package files are retained
with the external build evidence.

## Source and build evidence

The ordered mail patch series reconstructed each downstream commit tree and
the exact final source tree from the pinned upstream commit. Go tests,
ShellCheck, Bash syntax and eight Synology shell regression suites passed.
Hosted checks were not run. The candidate source and control changes are local.

The source comparison used `git range-diff` against the signed historical r2
stack. The product adaptation also references the six source and build patches
in the historical r3 delta, recorded at control commit
`a1d650844b484f59f7bb7cecf2ae434d41ca5c16`. Replaying all seven historical
mail patches onto r2 reproduced the historical r3 tree. Original r3 source
signatures were unavailable. The r3 package and runtime results describe that
historical candidate.

- [Candidate identity](../../../tests/releases/v1.106.7-r1/release-identity.yaml)
- [Source validation](../../../tests/releases/v1.106.7-r1/source-validation/summary.json)
- [Reproducible build evidence](../../../tests/releases/v1.106.7-r1/reproducible-build/manifest.json)
- [Patch series](../../../patches/v1.106.7-r1/series)

## Signed source recovery

Restore the external `tailscale-synology-v1.106.7-r1-signed-source.bundle` from the artifact
directory and check it against `signed-source-SHA256SUMS`. The bundle
requires upstream commit `d2641f8fb86254fe12d145ff57e6846603ef0257` and needs only the
official upstream repository. Run this from the directory containing the
bundle and its checksum file.

```bash
bash <<'RECOVER'
set -euo pipefail
sha256sum --check --strict signed-source-SHA256SUMS
bundle="$(realpath -- tailscale-synology-v1.106.7-r1-signed-source.bundle)"
mkdir -- recovered-source.git
git init --bare recovered-source.git
git -C recovered-source.git fetch --depth=1 --no-tags \
  https://github.com/tailscale/tailscale.git \
  refs/tags/v1.106.7:refs/tags/v1.106.7
test "$(git -C recovered-source.git rev-parse 'refs/tags/v1.106.7^{commit}')" = \
  d2641f8fb86254fe12d145ff57e6846603ef0257
git -C recovered-source.git bundle verify "$bundle"
git -C recovered-source.git fetch "$bundle" \
  refs/heads/work/v1.106.7-r1-synology:refs/heads/work/v1.106.7-r1-synology
test "$(git -C recovered-source.git rev-parse 'refs/heads/work/v1.106.7-r1-synology^{commit}')" = \
  ed24adec8fda1f8381b26209d8bffc3de54b467a
test "$(git -C recovered-source.git rev-parse 'refs/heads/work/v1.106.7-r1-synology^{tree}')" = \
  e60b83eb5bac806ccec43d6a3dc9fca2f4289ba0
RECOVER
```

An independent shallow restore recreated the exact candidate commit and
tree. Git object validation and all 5 signature and sign-off
checks passed using the existing pinned control signer file.

## Companion dependency

The installed dependency metadata identified `iptables-netfilter-extensions`
`1.1.0-2` for `geminilake` and a DSM floor of `7.3-86009`. A separate
offline rebuild passed checks of the kernel module, userspace plugins and
embedded package checksums. All eight paths and digests recorded in the
installed payload manifest match the rebuilt manifest. The rebuilt inner
archive checksum differs from
the installed metadata checksum. The deployed whole-SPK SHA-256 remains
unknown. The rebuilt companion is retained with its separate recovery
evidence. DSM validation of the dependency and this candidate is pending.

## Pending DSM hardware checks

Hardware validation on DS920+ and DSM 7.4.1 remains pending for the exact
sideload SPK. The acceptance record must cover install or upgrade, attended
root bootstrap and rollback, startup and restart, TUN recovery and reboot,
IPv4 and IPv6 forwarding and netfilter reconciliation, and package dependency
behavior. The accepted production release is
[1.98.96-r2](../v1.98.96-r2/README.md).
