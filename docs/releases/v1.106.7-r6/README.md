# Synology v1.106.7-r6 shutdown qualification

**Unaccepted local build.** The [candidate input](../../../release/candidates/v1.106.7-r6.yaml)
pins upstream v1.106.7 and the sealed r5 predecessor. The DSM 7
sideload version is `1.106.7-700106168`. The Package Center reference
uses `1.106.7-720106168`. Keep the verified companion at `1.1.0-4`.
Use only the sideload for future attended testing. Both packages require
DSM 7.3-86009 or newer. Hardware acceptance is outstanding.

See the [5R-G through 5R-L correction record](CORRECTIONS.md) for the
34-commit checkpoint. The [vendor analysis](RESEARCH.md) documents
why the previous 31-commit checkpoint required changes. Its patch digests
and line numbers refer to that earlier checkpoint.

## Why the stop needs a second check

During the prior r4 trial, DSM reported a stopped service. The daemon,
reconciler and tunnel were gone. Both families still had populated
`ts-input` and `ts-forward` chains without incoming references. In IPv4
the fourth jump in `DEFAULT_POSTROUTING` still reached `ts-postrouting`
after a libvirt jump and two unrelated masquerade rules. Its jump counter
advanced while the marked MASQUERADE rule stayed at zero. The observation
shows traversal only.

The ordered fixture in `util/linuxfw/iptables_synology_verify_test.go`
models the retained residue. The provider fixture in
`util/linuxfw/iptables_synology_prune_test.go` also starts with the
running topology. It checks automatic removal of seven empty DSM parents,
the two shared parents that must survive, optional IPv6 NAT, interruption
before or after each deletion, and recovery from a fresh observation.
An unrelated table change still stops the current plan. These fixtures
cannot identify the writer of the historical changes.

An [operator trace](https://github.com/telnetdoogie-labs/synology-docker/issues/134#issuecomment-6913634316)
associates interface events with delayed DSM firewall work on another
system. A [separate report](https://github.com/tailscale/tailscale/issues/18968#issuecomment-4162648852)
places Docker masquerade rules under the same DSM parent. These are
community observations. They do not establish a DSM contract for parent
names or a maximum settle time. Preserve [Docker](https://docs.docker.com/engine/network/firewall-iptables/)
and [libvirt](https://libvirt.org/firewall.html) policy. Legacy
[xtables concurrency limits](https://man7.org/linux/man-pages/man8/xtables-legacy.8.html)
still apply between observation and a write.

## Interpreting r6

- DSM service status describes processes. A stop can complete even if
  firewall verification fails. The package reports a separate
  `synology-netfilter-stopped: clean` or `synology-netfilter-stopped: incomplete`
  result. An error returned by the DSM router on close also emits the
  fixed `synology-router-close: incomplete` line, including after normal
  daemon output is capped. Investigate any error even if a later read
  looks clean.
- For a separately authorized check on an already approved r6 installation,
  the trusted outer bootstrap's `verify-stopped-netfilter` action verifies
  approval, payload and process state and calls the private, read-only
  daemon option. A missing, unexpected, timed out or failed result is a
  hold. No clean verdict authorizes any mutation.
- The verifier reads active legacy tables in both families and compares
  two complete observations. It rejects remaining managed rows, references
  or declarations and ambiguous mark usage. It compares rules in order
  and ignores counters. Check policy routing, identity, native defaults,
  forwarding settings, host firewall policy and the companion separately.
- The existing standalone cleanup path, also used during daemon startup,
  checks each selected writer's legacy backend and reuses that path. It
  checks the complete plan and independently verifies the final state. Unknown ownership
  or unexpected table changes stop the plan. A failure can leave a partial
  result. Never replay a stale deletion, flush a shared table, delete a DSM
  parent by name or reset shared sysctls. Generic
  [tailscaled cleanup](https://github.com/tailscale/tailscale/blob/d2641f8fb86254fe12d145ff57e6846603ef0257/cmd/tailscaled/tailscaled.go#L561-L569)
  also handles DNS and routing and its exit code alone cannot establish
  netfilter recovery. The stop verifier never invokes it.
- Before relinquishing the approved r6 payload, the bootstrap uses a
  separate settled verdict. Each observation checks two complete reads.
  It requires at least 11 matching observations over at least ten seconds.
  A different clean observation or a gap over three seconds restarts
  the interval. Incomplete evidence, residue or an expired 30-second
  deadline blocks the operation. The outer command has a 35-second
  watchdog. Recheck over a longer interval in the lab.

Removal, an approved reinstall and rollback after a start attempt require
the settled verdict. An unsuccessful start does not prove that networking
never changed. When the stopped checks fail after that attempt, retain the
approval and private transaction for attended recovery. Do not erase the
transaction or attempt another start. Successful transaction completion
removes the empty parent. Any transaction parent left on r6 blocks the
upgrade hook. On older versions, a visible entry or listing error blocks
the upgrade. Only a recognized older layout can defer inspection of a
root-owned private parent to the required administrator check.

When starting a stopped package, the [routing preflight](CORRECTIONS.md#routing-when-starting-a-stopped-package)
checks reserved policy priorities, aliases, table 52, per-link forwarding
and native IPv6 defaults. A hold can occur before a write or after a
partial setup. Inspect the host state over independent management access
before deciding how to recover. Do not retry automatically.

## Upgrading from a prior revision

[DSM calls the new preupgrade script](https://help.synology.com/developer-guide/synology_package/scripts.html)
after stopping an active old package. It may skip the old stop for an
already-stopped package. The new hook is a check only. It reads the old
layout and [old package version](https://help.synology.com/developer-guide/synology_package/script_env_var.html)
and rejects remaining bootstrap approval or unsafe privilege selection.
The [package account](https://help.synology.com/developer-guide/privilege/privilege_config.html)
cannot certify the live firewall or the contents of a private legacy
transaction directory. Keep a separate privileged check for both.

**An older package does not acquire the r6 stop verifier.** Before
authorizing approval removal on a prior release, check its manifest,
root-owned payload, transaction directory and stopped identity over
independent management access. Confirm recovery media, encrypted backup
and the uniqueness of the node identity. Review the original running and
stopped states and require the external comparison below. Repeat after
any authorized change and immediately before upgrade. An active approval,
incomplete transaction, unverified network or unexplained change blocks
progress. The earlier r4 residual NAT case fails this qualification.
Do not use installation, restart or a forced downgrade to clear it.

### Offline comparison for the reviewed managed host

Use the control worktree on Linux with Python 3.11 or later. The
`stopped-managed` profile is specific to this trial. It expects exactly
IPv4 filter, mangle, nat and raw, and IPv6 filter, mangle and raw. The
three global settings in this trial were all 1. These values document
observed state. The checker makes no sysctl writes. Preserve the
default stopped-r3 profile for its original baseline.

Collect two independent, private snapshots with the package stopped.
Confirm the same boot, network namespace, verified provider paths,
package and process state, capture times and complete active table
inventories. Preserve the original foreign policy reference. Confirm all
commands exited successfully with no diagnostics. Never put raw captures
under version control.

- For each family and time, place the matching save executable's exact
  `--version` stdout line immediately before its complete legacy export,
  without a blank separator. For example, the first line may be
  `iptables-save v1.8.3 (legacy)` or `ip6tables-save v1.8.3 (legacy)`.
  [Upstream iptables 1.8.3](https://www.netfilter.org/projects/iptables/downloads.html)
  can omit the backend suffix from the generated table headers. Do not
  manually add a legacy label. Use the same provider for both commands.
  An [unqualified table export](https://man7.org/linux/man-pages/man8/iptables-save.8.html)
  covers the loaded tables. Check success and completeness independently.
- For each sysctl snapshot include exactly `net.ipv4.ip_forward`,
  `net.ipv6.conf.all.forwarding` and `net.ipv4.conf.all.src_valid_mark`
  as key/value lines. Use six distinct regular files in total.

```bash
python3 -IB scripts/nas/compare-synology-rollback.py \
  --profile stopped-managed \
  --before-ipv4 "$early4" --after-ipv4 "$delayed4" \
  --before-ipv6 "$early6" --after-ipv6 "$delayed6" \
  --before-sysctl "$early_settings" --after-sysctl "$delayed_settings"
```

A zero exit means the supplied ordered snapshots satisfy the profile.
The comparison cannot prove origin, collection success, elapsed time,
absence of changes before the first snapshot, or application delivery.
The original reviewed policy and an independent live check are required.

## Earlier 5R-F source checks on Docker-01

The focused Go selection passed 68 top-level tests and 302 subtests across
nine packages. The race detector covered 14 of the tests and 55 subtests
in a separate run. The full linuxfw suite passed. The package tests that
construct artifacts were outside this source-only run. The bootstrap and
preupgrade fixtures passed 44 cases each. The offline comparison suite
passed 21 cases. Independent review repeated the failed-start case and
checked the correction for interrupted transactions and writer selection.
These results describe the previous source checkpoint. See the
[correction record](CORRECTIONS.md) for the subsequent tests and replay.

## Local build and verification on Docker-01

Two signed commits follow the 5S build. They rename 25 subtests for
Tailscale vet and limit pull request linting to a local Git diff. CI checks
both parents of the test merge before comparing it with the event base.
The control validator disables automatic maintenance in temporary replay
clones and retries a nonempty directory once. Persistent errors still fail.

The updated source stamp changes both package hashes. The DSM version
numbers are unchanged. Use the new hashes below to distinguish the builds.

The [result](../../../tests/releases/v1.106.7-r6/release-identity.yaml)
pins signed source `5d7ffb45c9d2de89d19eb1e3d65bfed586802278` and tree
`9ffdff5e32381fd07513e67bf17ffa9e7195c2bf`. All 36 signatures and
sign-offs verified. Replaying the mail series reproduced every tree.
An isolated restore of the signed source bundle required the exact upstream
commit in the result. The bundle preserves the original commit signatures.

The [build record](../../../tests/releases/v1.106.7-r6/reproducible-build/manifest.json)
covers a direct wrapper build and a candidate rebuild on the same host
using Go 1.27.4 and the same verified modules. The rebuild used an empty
compilation cache. Each complete SPK matched its first build byte for byte.
Both packages contain the same inner archive. The outer privilege files
differ. Select by [role and SHA-256](../../../tests/releases/v1.106.7-r6/release-assets.tsv).
Keep both roles in separate directories. The SPKs and bundle are retained
outside Git under `tailscale-synology-dsm-v1.106.7-r6-artifacts-5d7ffb45c/`
beside the product checkout.

The [test summary](../../../tests/releases/v1.106.7-r6/source-validation/summary.json)
records nine passing Go packages, skips, 119 offline control cases and ten
passing shell suites. All 44 bootstrap and 64 routing cases passed.
The mock hung-start rollback stayed within its original deadline on
this revision. The earlier 5S timeout remains relevant under load.
Each packaged CLI reached an isolated mock LocalAPI. DSM startup,
shutdown and routing still require hardware qualification.

Verify the seven records against the [checksum list](../../../tests/releases/v1.106.7-r6/SHA256SUMS)
with SHA-256 `5c0c65a6814f5875273ae379a85f38209d4794620364ed928328c6cc61f79f57`.
Keep r4 stopped and preserve the existing recovery material. This local
result grants no permission to install, bootstrap, reboot or publish.

### Next iteration only

The general builder still offers an unflagged DSM 7.2 x86_64 sideload.
It shares the Package Center filename and version with different active
privileges. The release wrapper already excludes it. Reserve that x86_64
track for Package Center during both enumeration and direct builds.
Keep the DSM 7 x86_64 sideload and all other architectures unchanged.

The external draft `next-iteration/exclude-generic-dsm7-2-x86_64.diff`
under the earlier `tailscale-synology-dsm-v1.106.7-r6-artifacts-337bd4313/`
directory has SHA-256
`5032350dc1e9c1ce49f40ae63b3d0d2f091110130f45e496ccaa3cdde5881526`.
It passed 11 focused tests on disposable copies. It remains outside the
r6 source and patch series. Review and rerun the package suite when
applying it to the next signed source stack.

## Remaining lab gates

Qualify the stock legacy 1.8.x providers. Verify the absolute save paths
`/usr/bin/iptables-save` and `/usr/bin/ip6tables-save` as well as the
effective active daemon writers. The standalone cleanup check cannot
attest the active router's provider. A machine with `/proc/net/if_inet6`
and no `/proc/net/ip6_tables_names` cannot pass the stopped gate even if
startup succeeded. Hold other backends and incomplete inventories for
separate qualification.

Use matching DSM hardware and a disposable identity. Check vendor save
headers, provider selection, process visibility, timeouts, approval and
rollback with startup disabled, clean and interrupted stops, delayed
reloads and shared Docker and VMM activity. Preserve ordered foreign rules
and observe startup and exit over time. Qualify a supported uninstall and
manual reinstall of the exact fallback using only matching lab state.
Keep the [r5 startup and transit gates](../v1.106.7-r5/README.md#offline-reboot-check),
including actual forwarded traffic, return path, source translation and
the intended native IPv6 default.

To set this candidate aside, preserve the separate worktree and continue
using the pinned r5 source for comparison. No service change is needed.
