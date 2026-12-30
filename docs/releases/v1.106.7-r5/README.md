# Synology v1.106.7-r5 local build

**Unaccepted local candidate.** Both [5N package builds](#5n-local-build-and-review)
matched by role. Hosted validation and DSM acceptance remain open.
There is no r5 release tag.
The companion stays at `1.1.0-4`. The [reboot analysis](RESEARCH.md)
explains which observations from r4 led to the changes.

## Source and scope

The [reviewed input](../../../release/candidates/v1.106.7-r5.yaml) pins
the annotated upstream tag, its target, the preceding source commit
and tree, and the two x86_64 package numbers. The
sideload is `1.106.7-700106167`. The Package Center reference is
`1.106.7-720106167`. Verify each artifact by filename and SHA-256.

| Item | Identity |
| --- | --- |
| Upstream tag | `v1.106.7` at `6e0a772fa5d9d98389f6d118a464d6e7a571eb9d` |
| Upstream commit | `d2641f8fb86254fe12d145ff57e6846603ef0257` |
| r4 source | `ee4d1f74e323ba099e5d53a311b99faa0d4acdb9` |
| Work branch | `work/v1.106.7-r5-synology` |
| r5 source | `cd86a9c9897675ae1677bb0563e90adb0071da7d` |
| r5 tree | `63a251ee724dae8aab3fa931c4193c125c907966` |
| Candidate input SHA-256 | `71b9b2ebf85761946461d60331dee30c7fdf06698054db66d17064fb244c86c5` |
| Patch order SHA-256 | `33662f0ceea55122904d93d41f943b779585509023e56df0d7ec6a68ea302885` |
| Patch checksum list SHA-256 | `c3d7cc2c6132f0bccdebd7e227fa48084f306cddd920392e8e412cbffc417219` |

The first 20 downstream commits are unchanged from r4. The additions select
the new package revision and branch, bound retries to three total
plans, and associate health recovery with the exact router error.
A review correction refreshes the Docker warning during recovery.

- In DSM managed iptables mode, read and plan again after compatible
  external changes before any write or at the final check after verified
  writes. Check the other tables for harder errors. Keep the verified
  ownership record. Never replay a stale command. Fail on a changed
  managed rule, ownership or policy, on an uncertain mutation or on
  continued contention. Leave no-divert and removal outside this retry.
- Only the sole eligible firewall failure of the current configuration
  can be retired after complete, active verification. Preserve other
  router errors, mixed failures and newer results. Keep the worker's
  history, including failed iterations.
- Keep operator rules in place. Hold this trial if either IPv4 jump
  moves behind other rules inside its effective parent. Changing
  a DSM default route or moving another service's hooks is outside
  the recovery mechanism.

## Offline reboot check

This additional check reads seven separate private regular files on
Linux using Python 3.11 or later. It never contacts the NAS. Run its
synthetic tests from the control worktree.

```bash
python3 -IB tests/quality/check-synology-reboot.py -v
```

For a future, separately authorized attended trial, keep the full
[runtime checks](../../../scripts/README.md#nas-tools), companion check,
identity comparison and independent management session. Record package
identity, host, collection times, boot IDs, daemon and worker start
times, process IDs and namespace with the private evidence. Verify that
the worker is the original worker for this boot. Require progress
over the runtime observation window. A replacement worker can start
its counters at zero.

Collect the approved native IPv6 baseline before reboot. After startup
and again after other services settle, use matching private captures
for each observation. Keep the same accepted preboot reference. Do not
substitute a new baseline to make the comparison pass. Check exports
completed successfully in the daemon's network namespace. Protect
capture directories and files and keep them outside Git.

| Input | Source of the private capture |
| --- | --- |
| `STATUS_JSON` | `tailscale status --json` |
| `PREFS_JSON` | `tailscale debug prefs` |
| `RECONCILER_HEALTH` | `/run/tailscale-synology/reconciler.health` |
| `IPV4_FILTER_SAVE` | Complete `iptables-save -t filter` |
| `IPV4_NAT_SAVE` | Complete `iptables-save -t nat` |
| `IPV6_DEFAULT_BEFORE` | Preboot `ip -6 route show table main default` |
| `IPV6_DEFAULT_AFTER` | Postboot `ip -6 route show table main default` |

Example for the approved profile with route acceptance disabled. Bind
the variables to the matching private file paths on the validation host.

```bash
python3 -IB scripts/nas/check-synology-reboot.py \
  --expected-accept-routes false \
  --status "$STATUS_JSON" --prefs "$PREFS_JSON" \
  --worker-health "$RECONCILER_HEALTH" \
  --ipv4-filter "$IPV4_FILTER_SAVE" --ipv4-nat "$IPV4_NAT_SAVE" \
  --before-ipv6-default "$IPV6_DEFAULT_BEFORE" \
  --after-ipv6-default "$IPV6_DEFAULT_AFTER"
```

Require exit zero for each observation. Only the exact route advisory
with or without a final period is allowed when both intent and
`RouteAll` are false. Require `Running`, a completed iteration,
zero cumulative worker failures and a successful last status. Require
a unique unconditional first jump to each managed IPv4 child in its
effective FORWARD or POSTROUTING parent. Require one native IPv6 default
with unchanged device, gateway, metric and other compared attributes.
A countdown in the route lifetime is expected.

The file check cannot authenticate captures or establish freshness.
It checks jump placement and unconditional termination. Overlapping
conditional rules can still prevent delivery. Verify the actual
forwarding decision, source translation and return path using an
approved separate destination and fresh connections. Direct NAS
traffic alone leaves forwarding unqualified. Follow the [evidence
plan](RESEARCH.md) for IPv6 route selection and packet traversal.

## 5M source verification

The scoped tag verifier matched the local upstream tag, target, tree
and pinned SSH signature. The initial SSH remote lookup did not
authenticate. A read-only HTTPS lookup on the public fork found
neither exact candidate branch. The local worktree was prepared using
the pinned predecessor and standard hook and signing setup. Recheck
remote names and permissions before any hosted work.

All 25 downstream commits passed signature, direct-parent and
sign-off checks. Every replayed tree matched its signed original.
The accepted manifest and earlier candidate records are unchanged.

- Pinned Go 1.27.4 on Linux. The selected standard tests across ten
  packages passed 129 top-level tests and 346 subtests. Upstream
  explicitly skipped `TestNoDERPHomeWarnable`. Coverage included
  linuxfw, health, both router packages, dist, Synology metadata and
  focused CLI, daemon, ipnlocal and LocalAPI tests. Formatting passed
  for nine Go files. Focused `go vet` passed for health, linuxfw,
  osrouter and Synology packaging. The separate filename fixture
  deliberately uses a missing destination and verifies that no SPK
  is created.
- The targeted recovery tests cover late publication, overlapping
  errors, skipped or canceled repairs, and Docker warning changes.
  Selected fake-router tests passed with the race detector. The
  firewall contention cases also passed 15 repeated runs.
- Before the final Docker warning correction, an optional
  `ts_omit_iptables` run reproduced the two
  [known detector assertions](../v1.106.7-r4/README.md)
  in `TestPickFirewallModeFromInstalledRules` for
  `using-iptables-legacy` and `no-firewall-iptables-only`.
  They expect iptables when it is compiled out. The ordinary
  configuration passed. On the final source, ten selected optional
  tests and 36 subtests passed with those two cases explicitly
  excluded. The complete optional suite remains open.
- Eight product shell suites passed. Offline controls passed 19 reboot,
  54 runtime, 12 rollback and 25 companion tests. The last suite
  included the retained companion, SHA-256
  `73e53edc36ebd30af803c34d985df8c3501c8b227b8bb4033ee2cd245b0641f9`.
- A combined synthetic replay of the observed boot pattern failed
  five independent checks. It surfaced the router error, cumulative
  failures, both late jumps and the changed IPv6 device. The route
  preference passed. A clean sample with the advisory passed all
  six checks. No live captures from an r5 boot exist.
- Independent review found a missed Docker warning update and an
  unreachable positive return fixture. Both were corrected. The
  reviewer checked the signed corrections and found no remaining
  source blocker.

The [ordered export](../../../patches/v1.106.7-r5/series) reproduces
the source trees. Preserve the original signed commits separately from
the mail patches. Re-export and repeat verification after any correction.

## 5N local build and review

Two builds on the same Linux amd64 host produced byte-identical
packages for each role. Each SPK is 42,109,440 bytes. The first build
used the shared compilation cache. The independent build started with
an empty compilation cache and a separate temporary directory. Both
used pinned Go 1.27.4, the verified module cache, offline module
resolution and Git committer epoch `1798612160`.

| Retained file | SHA-256 |
| --- | --- |
| `sideload/tailscale-x86_64-1.106.7-700106167-dsm7.spk` | `2d039efbece20b17d13418085b0d0375cf172cd8a145cefd511522174d803c51` |
| `package-center-reference/tailscale-x86_64-1.106.7-720106167-dsm7-2.spk` | `82f05ef9b1ae0319a110891091b5dbad6a81c773d3418642794066a42e2d6e2f` |

The external artifact directory beside the source worktree is
`tailscale-synology-dsm-v1.106.7-r5-artifacts-cd86a9c98`.
Keep the [result](../../../tests/releases/v1.106.7-r5/release-identity.yaml),
[asset ledger](../../../tests/releases/v1.106.7-r5/release-assets.tsv),
[source receipt](../../../tests/releases/v1.106.7-r5/source-validation/summary.json)
and [reproduction record](../../../tests/releases/v1.106.7-r5/reproducible-build/manifest.json)
together. The SHA-256 of the [evidence checksum list](../../../tests/releases/v1.106.7-r5/SHA256SUMS)
is `4d8331d4a6c8c4503fd4787fc3156ca705bbe3c75c01315a43d145a4927ad08a`. A standalone restore of the incremental bundle from the
pinned upstream commit passed strict Git integrity checks and recovered
all 25 original signatures, matching sign-offs and trees.

### Package findings

- Both roles embed `1.106.7-25-tcd86a9c98` in the CLI and daemon.
  The shared inner archive SHA-256 is
  `7ab46dbc4047c284b57bfb0864ff38c6f6370e6426d7d30edf139f87c8e6f355`.
  The [independent archive inspection](../../../tests/releases/v1.106.7-r5/reproducible-build/static-package-review.json)
  checked both roles, each with 19 outer members, 11 inner members,
  16 root payload records and five lifecycle scripts.
- The [r4 comparison](../../../tests/releases/v1.106.7-r5/reproducible-build/previous-package-comparison.json)
  found only the CLI and daemon changed in the inner payload. The
  outer differences were the inner archive, root payload manifest
  and INFO version, creation time and extraction size. File modes,
  ownership, service scripts and role-specific privilege settings
  matched r4. Both revisions report CGO enabled. ELF inspection found
  no external program interpreter or required shared library entries
  in either binary.
- Use only the sideload role for a future attended trial. Its active
  package privilege has no tool capabilities. The Package Center
  reference declares capabilities for the daemon. Both require DSM
  `7.3-86009` or later and companion `1.1.0-2` or later. This trial
  retains the verified `1.1.0-4` companion.
- Both packaged CLIs [sent the expected reconciliation request](../../../tests/releases/v1.106.7-r5/reproducible-build/package-action.json)
  to a private mock Unix socket and received HTTP 200. This tests
  the request format. It cannot establish daemon behavior on DSM.

### Test scope and remaining uncertainty

All five deferred packaging cases passed. The canonical release
validator passed all nine Go packages and reproduced the exact
source tree. The offline controls passed 19 reboot, 54 runtime,
12 rollback and 25 companion tests with the retained companion SPK.

A supplemental loopback-only run reported an `ipn/ipnlocal` failure.
Its disposable log was removed before the failing assertion was
captured, so the cause remains unknown. A focused rerun, a complete
isolated repeat and the separate clean-cache release validation
passed. The isolated repeat recorded 506 top-level tests and 1,934
subtests passed, with 16 top-level and three subtest skips. Its full
log is retained privately. If the failure recurs, preserve the first
failing assertion and test context before any retry.

The [version update procedure](../../runbooks/tailscale-synology-version-update.md)
still requires separate hosted checks and attended DSM qualification.
Keep the reboot, forwarding, source NAT and native IPv6 checks open.
No automatic changes to DSM routing or operator-owned rules are
authorized by these results.

To set this candidate aside, keep the r5 branch and evidence intact
and continue using the pinned r4 worktree for comparison. The r4
reboot qualification remains open. No r5 package has been installed.
There is no live service or networking change to undo.
