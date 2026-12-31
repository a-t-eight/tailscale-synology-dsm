# Scripts

Planned script groups:

- `patch/` — export, apply, refresh and compare patch series
- `build/` — build and inspect candidate SPKs
- `nas/` — human-invoked installation and acceptance tooling

## Release tools

- `release/prepare-version.sh` — plan a candidate from explicit upstream and
  accepted source pins, then create and configure its worktree on confirmation.
- `release/validate-release.sh` — verify signed source and patch replay.
- `release/build-candidate.sh` — reproduce a recorded candidate into a new
  external output directory and verify its package identities.

## NAS tools

- `nas/compare-synology-rollback.py` compares private firewall and sysctl
  captures offline. The default checks the original r3 baseline. Use
  `--profile stopped-managed` only for the
  [r6 managed stop procedure](../docs/releases/v1.106.7-r6/README.md#offline-comparison-for-the-reviewed-managed-host).
  Run `python3 -IB tests/quality/compare-synology-rollback.py -v` on Linux.
- `nas/check-synology-reboot.py` checks captured daemon and worker health,
  managed IPv4 jump order and the native IPv6 default after reboot. Follow the
  [r5 offline reboot procedure](../docs/releases/v1.106.7-r5/README.md#offline-reboot-check).
  Run the fixtures from the control checkout with
  `python3 -IB tests/quality/check-synology-reboot.py -v`.
- `nas/check-synology-companion.sh` checks the installed Geminilake companion's
  integration before bootstrap. Run it with Bash on DSM. Read the
  [companion runbook](../docs/runbooks/tailscale-synology-companion.md) for
  readiness, attended operation and recovery. Run the offline fixtures on
  Linux with `python3 tests/quality/check-synology-companion.py -v`.
- `nas/validate-synology-runtime.sh` checks a running, bootstrapped package.
  Run it as the attending administrator after startup. Keep its arguments and
  output private. Pin the expected package version, commit, node, address and
  relevant preferences using the options shown by `--help`.
- The published builds `1.98.96-700098096` and `1.98.96-700098097` use
  `var/tailscale-netfilter-reconciler.pid` under the package root. The
  historical `1.98.96-700098098` sideload and the v1.106.7 candidates require
  `/run/tailscale-synology/reconciler.pid`. A stale legacy file cannot satisfy
  the current check.
- The managed iptables check reads complete tables and validates parent
  jumps and live rules. Preserve intentional `off` or `nodivert` settings.
  The [r4 sideload trial](../docs/releases/v1.106.7-r4/HARDWARE.md) also
  checks the worker's private `/run/tailscale-synology/reconciler.health`
  over a 35-second interval. Its four decimal fields are the worker PID,
  completed requests, failed requests and last exit status. Require progress
  with no new failures.
- For the r4 sideload, pass `--expected-ipv4-udp-port PORT` and
  `--expected-ipv6-udp-port PORT` from the approved private runtime profile.
  Supply `0` for a family with no desired UDP rule, including disabled IPv6.
  Pass `--expected-cgnat-mode return` when the current node has the effective
  `disable-linux-cgnat-drop-rule` capability, or `--expected-cgnat-mode drop`
  when its absence has been confirmed. Establish these inputs independently
  of the observed firewall rules. The pinned build exposes the effective
  `AllCaps` set in `tailscale debug netmap`. Review it only in the private
  attended session because it contains peer details. SNAT and stateful
  filtering are checked against the running daemon's preferences. The
  validator requires the expected node ID and checks it in both samples.
  Each family with managed tables requires a trusted iptables provider at
  version 1.6 or later. Both samples must agree on the selected path, resolved
  executable, file identity, checksum and reported version.
- An approved r4 profile with enabled IPv6 and no IPv6 filter table requires
  `--expected-ipv6-udp-port 0` and `--expected-ipv6-tables LIST`. Supply the
  complete active inventory from the independent private profile, for example
  `raw,nat` or `raw`. Use `none` for a readable empty inventory. The
  validator checks the inventory twice and inspects IPv6 NAT when expected.
  IPv6 mangle is managed when filter is active. The standard enabled IPv6
  profile requires filter and mangle in both samples.
- The r4 validator reports structural runtime results. Complete the separate
  attended traffic gate and verify policy routing, DNS and LAN access.
- From the control checkout on Linux with Python 3.11 or newer, run
  `python3 tests/quality/validate-synology-runtime.py -v` for offline fixtures.
  The suite uses simulated processes and package tools and requires no NAS.
