# Tailscale Synology DSM v1.106.7-r2 candidate

**Unaccepted. DSM hardware checks are pending.**

| Field | Candidate identity |
| --- | --- |
| Upstream tag | `v1.106.7` |
| Annotated tag object | `6e0a772fa5d9d98389f6d118a464d6e7a571eb9d` |
| Upstream commit | `d2641f8fb86254fe12d145ff57e6846603ef0257` |
| Source commit | `73e01ac9e07bd2495521894d915cedc286b0f8e2` |
| Source tree | `c291723239335bb9501b3d4cffabcbf1559b454c` |
| Work branch | `work/v1.106.7-r2-synology` |
| Intended release branch | `release/v1.106.7-r2-synology` |
| Intended signed release tag | `release/synology-v1.106.7-r2` |
| Architecture | `x86_64` |
| Minimum DSM | `7.3-86009` |
| Package dependency | `iptables-netfilter-extensions >= 1.1.0-2` |

The isolated verifier confirmed the SSH signature for this exact annotated
tag object and checked the local tag, peeled commit and upstream tree. The
verification used the user-approved single-object scope. GitHub reports
`verified: false` and `unknown_key`, and Tailscale's formal authorization of
the signing key is unconfirmed.
[Upstream verification record](../../../release/upstream/v1.106.7/README.md)

## Predecessor and numbering

The source descends from [v1.106.7-r1](../v1.106.7-r1/README.md) at
`ed24adec8fda1f8381b26209d8bffc3de54b467a`, tree `e60b83eb5bac806ccec43d6a3dc9fca2f4289ba0`.
The DSM 7 rule reserves build suffixes 100 through 999. It assigns nine
revision slots to each upstream patch from 0 through 99, using
`100 + 9 * upstream_patch + (revision - 1)`. Upstream patch 7 and downstream
revision 2 produce suffix 164. DSM 6 retains stock package numbering. The
legacy Package Center DSM 7.0 target shares track 70 and was covered by Go
tests. The two package artifacts below are the sideload DSM 7 build and the
Package Center DSM 7.2 reference.

| Role | Previous build number | Candidate file | SHA-256 |
| --- | ---: | --- | --- |
| Sideload | 700106007 | `tailscale-x86_64-1.106.7-700106164-dsm7.spk` | `e0c47cf36678d7bf50996d7930265f265296c90ad2128eac80c9cf33ccf68229` |
| Package Center reference | 720106007 | `tailscale-x86_64-1.106.7-720106164-dsm7-2.spk` | `05209c0d498f2b7e122ec9870b59dd17c80b8fd1842be23221b5f100a8dc456b` |

Both build numbers increase for the same upstream package version and role.
DSM Package Center upgrade, downgrade and rollback behavior still needs
verification on hardware.

## Source and artifact verification

The five r1 source commits and the additional signed r2 changes form the
ordered patch series. All 6 pinned downstream
signatures and matching sign-offs passed, and every mail application
reproduced its exact commit tree. Go tests, ShellCheck, Bash syntax, eight
shell regression suites, and build-input guard checks passed locally. An
initial concurrent run exceeded a 5-second shell deadline by 1 second. The
unchanged suite passed in isolation. Hosted checks were not run.

Both builds ran `tool/build-synology-root-bootstrap.sh` from the exact signed source in fresh
external output directories. The build epoch came from the source commit
timestamp. The runs shared the pinned Go toolchain and module sources.
Build B used a fresh Go compilation cache. Both builds capped Go parallelism
at four. The matching SPK role archives
were byte-identical. Static checks verified each role's package identity,
dependency and authenticated root payload records.

- [Candidate identity](../../../tests/releases/v1.106.7-r2/release-identity.yaml)
- [Source validation](../../../tests/releases/v1.106.7-r2/source-validation/summary.json)
- [Reproducible build evidence](../../../tests/releases/v1.106.7-r2/reproducible-build/manifest.json)
- [Patch series](../../../patches/v1.106.7-r2/series)

The local rehearsal pin is the SHA-256 of the candidate evidence
`SHA256SUMS` file.

```text
dd5e4fcd78f4ccc5974e6078d72f91a37521b841d753943cb5ec1b0ab01f25ec
```

## Signed source recovery

Run these commands from the external artifact directory. The bundle requires
the pinned upstream object and contains the downstream signed commits. The
independent local restore verified all signatures with the existing control
signer file.

```bash
bash <<'RECOVER'
set -euo pipefail
sha256sum --check --strict signed-source-SHA256SUMS
bundle="$(realpath -- tailscale-synology-v1.106.7-r2-signed-source.bundle)"
mkdir -- recovered-source.git
git init --bare recovered-source.git
git -C recovered-source.git fetch --depth=1 --no-tags https://github.com/tailscale/tailscale.git refs/tags/v1.106.7:refs/tags/v1.106.7
test "$(git -C recovered-source.git rev-parse 'refs/tags/v1.106.7^{tag}')" = 6e0a772fa5d9d98389f6d118a464d6e7a571eb9d
test "$(git -C recovered-source.git rev-parse 'refs/tags/v1.106.7^{commit}')" = d2641f8fb86254fe12d145ff57e6846603ef0257
git -C recovered-source.git bundle verify "$bundle"
git -C recovered-source.git fetch "$bundle" refs/heads/work/v1.106.7-r2-synology:refs/heads/work/v1.106.7-r2-synology
test "$(git -C recovered-source.git rev-parse 'refs/heads/work/v1.106.7-r2-synology^{commit}')" = 73e01ac9e07bd2495521894d915cedc286b0f8e2
test "$(git -C recovered-source.git rev-parse 'refs/heads/work/v1.106.7-r2-synology^{tree}')" = c291723239335bb9501b3d4cffabcbf1559b454c
git -C recovered-source.git symbolic-ref HEAD refs/heads/work/v1.106.7-r2-synology
git -C recovered-source.git fsck --full
RECOVER
```

## Pending DSM hardware checks

The exact sideload SPK still needs DS920+ and DSM 7.4.1 validation for install
and upgrade, downgrade and rollback behavior, attended bootstrap, restart,
reboot and TUN recovery, IPv4 and IPv6 forwarding, netfilter reconciliation
and the module dependency. The accepted production release is
[1.98.96-r2](../v1.98.96-r2/README.md).
