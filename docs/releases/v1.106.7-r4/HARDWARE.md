# v1.106.7-r4 attended DSM qualification

**Blocked before build.** These are checks for a future attended session.
There are no r4 package checksums or approval to install, start or restart
anything. Preserve the stopped r3 deployment and the separate companion.

## Release prerequisites

Check the [corrective source record](README.md) against the
[original findings](MITIGATIONS.md). Resolve any open review issues before
seeking separate packaging approval.

- Verify the [r4 input](../../../release/candidates/v1.106.7-r4.yaml), the
  signed source tip, every sign-off, and the complete ordered patch replay.
  Keep the accepted manifest and earlier release records unchanged.
- With separate authorization, complete the [version update procedure](../../runbooks/tailscale-synology-version-update.md).
  Run the full test inventory including the tests that construct package
  fixtures. Use two independent builds of the same signed source. Require
  identical bytes within each role and inspect the outer and inner payload,
  version stamps, lifecycle scripts, owners, modes and package privileges.
  Seal the result and checksums before [hosted verification](../../runbooks/source-release-integration.md).
  A protected branch creation exception, if required, needs a fresh decision
  for the exact ref. Record any bypass and verify restoration before review.
- Require source integration approval and the exact accepted-for-testing
  head. Only the reviewed x86_64 DSM 7 sideload
  `tailscale-x86_64-1.106.7-700106166-dsm7.spk` is eligible for the trial.
  The Package Center reference has build `720106166`. A generic DSM 7.2
  sideload shares its filename and number but has different privileges.
  Confirm role and SHA-256 independently on each transfer.

## Before changing DSM

1. Establish independent LAN or out-of-band control and keep an attended
   session open. Record DSM version, boot identity, hardware and trusted
   firewall providers. The earlier trial used DS920+, Geminilake, DSM
   7.4.1-90080, kernel 4.4.302+. Reassess any drift.
2. Recheck the [companion](../../runbooks/tailscale-synology-companion.md)
   without activating or replacing it. Require `1.1.0-4`, its approved
   manifest, same-boot readiness, module registrations and extension
   availability. An installed package or an earlier READY result is
   insufficient. Stop if the boot changed or readiness cannot be established.
3. Verify stopped r3 `1.106.7-700106165`, signed source
   `597aefc4008074c716be4e98a58f100885aa7cb4`, disabled service, package
   ownership, missing bootstrap approval, absent worker, no pending
   transaction and a unique node identity. Verify the exact retained r3
   sideload against SHA-256
   `ae7d926ad19f895eebae0a7b5a2b0fefe80831b96f0fc7d3c5591604b660cd8f`.
   It is a stopped recovery point only. The [historical fallback](../../runbooks/tailscale-synology-deployment-rollback.md#select-the-fallback)
   has a different state and installer. Never silently substitute either.
4. Obtain approval for the chosen fallback and a matching fresh encrypted
   backup of stopped state. Validate the saved ciphertext and rehearse
   isolated recovery per the [rollback procedure](../../runbooks/tailscale-synology-deployment-rollback.md).
   Record the exact current backup separately from pre-r3 backups. Never run
   a duplicate of the NAS identity. Require an approved, rehearsed recovery
   path before a package change.
5. Capture both firewall exports, policy rules, routes and defaults, network
   namespaces, interfaces, forwarding and source-mark settings. Preserve
   DSM and Docker rule order. Establish a new baseline including any empty
   IPv6 mangle table and repeated kernel unreachable routes already present.
   Compare raw and normalized results. Investigate discrepancies.
6. Verify the installed utilities support the validator and worker operations,
   including iptables 1.6 or later with a five-second lock wait for each
   required family, protected temporary files and atomic rename.
   Keep secrets, private network details and raw status output out of Git.

## Separate attended checkpoints

- **Package only.** After explicit upgrade approval, use DSM Package Center
  with startup unchecked. Verify package identity, payload, stopped state,
  retained node and preferences, permissions and absence of root approval.
  Stop on automatic startup or any mismatch.
- **One bootstrap.** Obtain fresh authorization, recheck the preflight and
  intended managed iptables profile, then use the root-owned package script
  from the [runtime procedure](../../package-runtime.md). Preserve deliberate
  `off` or `nodivert` settings and stop the managed-mode trial in that case.
  Never repeat a command after a disconnect without first checking its result.
  A timed-out probe still fails startup even if a subsequent listing
  confirms cleanup. Inspect the actual chains and any residue before
  deciding on recovery.
- **Runtime.** From the attended LAN session, run the trusted
  [runtime validator](../../../scripts/nas/validate-synology-runtime.sh) with
  the exact version, commit, sideload path and digest, expected node ID,
  address, [expected ports and CGNAT mode](#independent-runtime-inputs)
  and relevant preferences from the private record. Require the same
  daemon and worker lifetimes and namespace, real rules and reachable jumps
  in each enabled table, and a completed successful reconciliation with no
  additional failure between samples. Repeat after the 120-second startup
  phase to cover the 30-second steady cadence. A worker PID alone is
  insufficient. Never call the modifying debug endpoint as a read-only check.
- **Traffic.** Only after structural checks pass, verify LAN and DSM HTTPS
  continuity, routing, DNS, firewall order, health, and approved peer traffic
  in the relevant families. A jump can still be preempted by earlier DSM
  policy. Use the [packet traversal matrix](MITIGATIONS.md#proving-packet-traversal). Validate convergence after an
  authorized firewall reload and service restart in subsequent windows.
  Reboot persistence requires its own approval.
- **Stop on failure.** Preserve a sanitized failure record. Distinguish a
  command's exit status from subsequent validation. Inspect actual state
  before any removal. The daemon remembers an unverified new mangle
  delegation only in the current runner. Preserve evidence of the actual
  parent and rule position. An empty misplaced delegate can still block
  repair. Never use a restart to clear this condition. With separate
  permission, use the signed outer removal procedure. Confirm that the
  package is stopped and that approval, worker files, owned chains,
  jumps and connection marks are absent. Compare both firewalls, routing,
  forwarding and source marks against the new baseline.
  Use the [offline comparison](#offline-rollback-comparison) as one check.
  Bootstrap removal does not restore all system settings. Request separate
  approval for any correction, package rollback or state restore. Leave
  unrelated rules, kernel modules and the companion intact.

Record each gate independently. No signing of a release tag, publication
or production acceptance follows from a successful offline test or from
one successful startup.

## Independent runtime inputs

Collect these privately during the authorized runtime check. The
[validator options](../../../scripts/README.md) require a stable profile.
If any input is uncertain or changes during the two samples, stop and
establish the current profile before drawing conclusions.

- Supply `--expected-node-id` from the stopped identity record. Compare
  both samples with that same node and verify the preferences separately.
- Supply `--expected-ipv4-udp-port` and `--expected-ipv6-udp-port` from
  the actual per-family Magicsock bindings. Correlate daemon ownership,
  socket family, namespace and the port update in private runtime evidence.
  Do not assume 41641 or copy the port from the rule being tested. Use
  zero only where no UDP rule is expected, including disabled IPv6.
- For the standard enabled IPv6 profile, require filter and mangle.
  A missing table holds qualification. Only a separately established
  profile with enabled IPv6 and no filter may use `--expected-ipv6-tables`
  together with `--expected-ipv6-udp-port 0`. Supply the complete active
  inventory from the independent baseline, for example `raw,nat` or `raw`.
  Use `none` only for a readable empty inventory. Both samples must match.
  The validator checks NAT if present and skips the IPv6 provider if
  neither NAT nor filter is active. Never derive an exception from a failed
  runtime sample.
- Set `--expected-cgnat-mode` to `return` only when the effective node
  capability set includes `disable-linux-cgnat-drop-rule`. Use `drop`
  after confirming its absence. Inspect only the membership result from
  the pinned daemon's `debug netmap` effective `AllCaps` in memory.
  Keep raw peer data, identity and private addresses out of reports.
- Confirm that the resolved providers, their versions, active tables and
  families agree with the daemon. Compare quiet full-table listings with
  the independent exports. A 35-second sample without a completion holds
  acceptance. Record elapsed request time and contention independently.

## Offline rollback comparison

For each side of an approved recovery check, preserve complete standard
output from successful `iptables-save` and `ip6tables-save` captures and
a separate file with the three named sysctl values. Use the same boot,
namespace, locale, provider and options. Keep the files in private
storage outside Git. Check exit codes, diagnostics and capture provenance
separately. For markerless exports or shared `xtables` headers, confirm
the address family independently. The parser checks common match options
and table structure. It cannot authenticate a file or establish that a
successful export included every active table. Check against the active
table inventory. Six distinct regular files are required. A pair of copies
of the same capture cannot demonstrate recovery.

The following example runs the [offline comparator](../../../scripts/nas/compare-synology-rollback.py)
from the control checkout. Each variable represents an existing private
file. This command reads files only.

```bash
python3 -B scripts/nas/compare-synology-rollback.py \
  --before-ipv4 "$before4" --after-ipv4 "$after4" \
  --before-ipv6 "$before6" --after-ipv6 "$after6" \
  --before-sysctl "$before_settings" --after-sysctl "$after_settings"
```

For the stopped r3 profile, each settings file contains these three lines.

```text
net.ipv4.ip_forward = 1
net.ipv6.conf.all.forwarding = 0
net.ipv4.conf.all.src_valid_mark = 0
```

Require exit zero. The comparator ignores counters and capture times.
Changed policy, provider metadata, rule order, a newly empty table,
Tailscale residue or an unexpected setting holds the check. Compare
policy routing, routes including duplicates, interfaces, service state,
approval, identity, backup and companion readiness separately. A clean
comparison never authorizes correction of a setting or another startup.
