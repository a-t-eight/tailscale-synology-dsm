# Tailscale Synology DSM v1.106.7-r3 candidate

**Unaccepted. DSM hardware checks are pending.**

| Field | Candidate identity |
| --- | --- |
| Upstream tag | `v1.106.7` |
| Annotated tag object | `6e0a772fa5d9d98389f6d118a464d6e7a571eb9d` |
| Upstream commit | `d2641f8fb86254fe12d145ff57e6846603ef0257` |
| Source commit | `597aefc4008074c716be4e98a58f100885aa7cb4` |
| Source tree | `714280ee23faf32d22ee4c900f613651b0c61a23` |
| Work branch | `work/v1.106.7-r3-synology` |
| Intended release branch | `release/v1.106.7-r3-synology` |
| Architecture | `x86_64` |
| Minimum DSM | `7.3-86009` |
| Package dependency | `iptables-netfilter-extensions >= 1.1.0-2` |

The exact upstream annotated tag and its scoped SSH signature passed offline
verification. The pinned record documents the remaining uncertainty about
Tailscale's formal authorization of that signing key.
[Upstream verification record](../../../release/upstream/v1.106.7/README.md)

## Signed label correction

The final commit changes ten subtest labels by replacing spaces with
underscores. Focused Go tests and the custom Tailscale vet analyzer passed
on the corrected source. The previous twelve signed commits are exact
ancestors of the corrected head.

The previous candidate remains recorded at signed control commit
`2552d649f6d1e46636da14826bfcd8a9ef0b4de9`. Its source head is `4d31ddf007e934018ce6c766d1e08b0587b01b29` and its
local evidence seal is `e7208ea40be5873098d156c5d221e7b2ee0951a0f244be48113ae26371c05f74`. The original packages,
signed-source bundle, and hosted branch-creation receipts are retained in
`tailscale-synology-dsm-v1.106.7-r3-artifacts`. Read its hosted record with
`git show 2552d649f6d1e46636da14826bfcd8a9ef0b4de9:docs/releases/v1.106.7-r3/HOSTED-VERIFICATION.md`.

The corrected packages are in `tailscale-synology-dsm-v1.106.7-r3-artifacts-597aefc40`. The
r3 build numbers and filenames are shared across the two candidate builds.
Use each candidate's signed source head, artifact directory, role, and
SHA-256 to select a package. Hosted checks for the corrected head are
tracked in the [hosted verification record](HOSTED-VERIFICATION.md).

The package comparison preserved member inventory, permissions, ownership,
scripts, privilege records, dependencies, and DSM metadata. The observed
changes were build timestamps, the two stamped binaries, and their payload
manifest digests.

## Changes from r2

The signed source descends from [v1.106.7-r2](../v1.106.7-r2/README.md) at
`73e01ac9e07bd2495521894d915cedc286b0f8e2`, tree `c291723239335bb9501b3d4cffabcbf1559b454c`.

- The reconciler requests a write-authorized LocalAPI action. `tailscaled`
  repairs the running profile's enabled netfilter rules using its detected
  IPv4 and IPv6 tables. Probe errors defer repair, and incomplete initial
  setup is retried with the desired router configuration.
- Package status reports bootstrap-pending and partial runtime states.
  Repeated start can recover a missing reconciler alongside the running
  daemon. TUN setup validates the device and its directory ancestors before
  use, and creates a node only when the path is missing.
- The package target gate excludes DSM 6 and DSM 7.0 Package Center builds.
  The two candidate artifacts declare the minimum DSM version and the
  netfilter module dependency above.

## Package identities

DSM 7 build suffix `165` follows `100 + 9 * upstream_patch + (revision - 1)`
for upstream patch 7 and downstream revision 3. Each supported role's build
number increases by one from r2.

| Role | Candidate file | SHA-256 |
| --- | --- | --- |
| Sideload | `tailscale-x86_64-1.106.7-700106165-dsm7.spk` | `ae7d926ad19f895eebae0a7b5a2b0fefe80831b96f0fc7d3c5591604b660cd8f` |
| Package Center reference | `tailscale-x86_64-1.106.7-720106165-dsm7-2.spk` | `58374c5d1ae87b23421ed82cbd56da0690e874f5e965f59e7f3b9a37a12e63d5` |

The candidate wrapper builds exactly these two x86_64 roles. The generic
`cmd/dist` command also supports x86_64 DSM 7.2 sideload. That direct build
uses `720106165` and `tailscale-x86_64-1.106.7-720106165-dsm7-2.spk`. Its `conf/privilege` comes from
`privilege-dsm7`. The reference uses `privilege-dsm7.for-package-center`.
Use a separate output directory outside the candidate role outputs for
any direct build. Identify the reference by its sealed role and SHA-256.
[Target and lifecycle research](research.md)

## Local verification

All 13 downstream commits passed pinned SSH signature and matching
sign-off validation. Every ordered mail patch reproduced its exact commit
tree. Eight Synology shell suites, Bash syntax, ShellCheck 0.11.0 and all
focused Go tests passed with the repository-pinned `go1.27.4 linux/amd64`.
The Go fixtures use short temporary paths for Unix sockets. The shell
fixtures use the real `/tmp` path. An initial shell invocation through the
Go-only temporary alias failed the root-bootstrap trusted-ancestor check.
All eight shell suites passed with the corrected environment.

Docker-01 built each package role twice from the signed head. The runs used
the same pinned toolchain and module sources, the signed head's committer
timestamp, and an independent Go compilation cache for the second run.
The complete SPK bytes matched for each role. Both passed static archive,
metadata, dependency and root payload validation. Each packaged CLI sent
the exact reconciliation request to a private mock LocalAPI socket, and the
compiled action string was present in each packaged daemon.

- [Candidate identity](../../../tests/releases/v1.106.7-r3/release-identity.yaml)
- [Source validation](../../../tests/releases/v1.106.7-r3/source-validation/summary.json)
- [Reproducible build evidence](../../../tests/releases/v1.106.7-r3/reproducible-build/manifest.json)
- [Packaged debug action check](../../../tests/releases/v1.106.7-r3/reproducible-build/package-action.json)
- [Patch series](../../../patches/v1.106.7-r3/series)

The local rehearsal pin is the SHA-256 of the candidate evidence
`SHA256SUMS` file.

```text
cfc35144319bd7635f786ec5622081b7910738c6dea1b55ac414c5b568363215
```

The retained `tailscale-synology-v1.106.7-r3-597aefc40-signed-source.bundle` requires the pinned upstream commit.
Recovery in a standalone shallow repository verified the annotated tag,
restored all 13 signed downstream commits in order, and reproduced the
source commit and tree above. The bundle SHA-256 is recorded in the build
evidence.

## Pending DSM hardware checks

Acceptance requires testing the exact sideload SPK on DS920+ and DSM 7.4.1.
Validate install, upgrade, downgrade and rollback, attended bootstrap,
service restart and reboot, TUN recovery, the module dependency, and IPv4
and IPv6 traffic during firewall reloads and profile changes.

The periodic repair requires bounded or nonblocking xtables lock behavior.
With iptables versions 1.4.20 through 1.5.x, the library supplies unbounded
`--wait`, so the reconciler declines periodic repair when an enabled family
uses one of those versions. Record `iptables` and `ip6tables` versions on
the test system and exercise recovery with its supported tables.

A profile already configured with netfilter `off` stays off, including an
`off` preference left by an older interrupted repair. Confirm the intended
profile mode before assessing firewall recovery.

Review identified two edge cases for hardware follow-up. The worker only
repairs `on` profiles. If teardown after an explicit change to `off` or
`nodivert` fails, a later configuration change may be needed to complete it.
If initialization after a firewall backend hint change fails and succeeds
on the immediate retry, periodic recovery may register at the next router
`Set` call. Both findings come from source review.

The accepted production release is [v1.98.96-r2](../v1.98.96-r2/README.md).
