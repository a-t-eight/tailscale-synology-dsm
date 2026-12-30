# Synology v1.106.7-r5 source checkpoint

This is an unaccepted, local source candidate. There is no r5 package,
package checksum, hardware result or release tag at this checkpoint.
The companion stays at `1.1.0-4`. The [reboot analysis](RESEARCH.md)
explains which observations from r4 led to the changes.

## Source and scope

The [reviewed input](../../../release/candidates/v1.106.7-r5.yaml) pins
the annotated upstream tag, its target, the preceding source commit
and tree, and the two intended x86_64 package numbers. The intended
sideload is `1.106.7-700106167`. The Package Center reference is
`1.106.7-720106167`. Neither number identifies a built artifact.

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

## Verification and handoff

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
The [version update procedure](../../runbooks/tailscale-synology-version-update.md)
resumes at first build intake only with separate approval. Defer
SPK-producing tests, inspection, independent reproduction and the
result manifest until then. Hosted checks and attended hardware
acceptance remain open.

To set this candidate aside, keep the r5 branch and evidence intact
and continue using the pinned r4 worktree for comparison. The r4
reboot qualification remains open. There is no r5 service, package
or networking change to undo.
