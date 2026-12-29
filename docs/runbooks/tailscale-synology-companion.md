# Tailscale netfilter companion on DSM 7

Use the [paired candidate record](../../tests/releases/v1.106.7-r3-companion-1.1.0-4/qualification.json)
for the Geminilake companion `1.1.0-4` and Tailscale r3 sideload
`1.106.7-700106165`. The signed Tailscale package declares a minimum of
`1.1.0-2`. For this hardware trial require the exact reviewed pair. Package
Center status cannot establish that the privileged integration is active.

## 5F-A — Verify the artifacts and process check

1. Compare the signed commits and trees, pinned build inputs and both SPK
   SHA-256 values with the candidate record. Verify its own index with
   `sha256sum -c SHA256SUMS` in the record directory. This companion
   assessment is kept beside the sealed r3 evidence to preserve the signed
   integration record. Verify the retained SPK and
   build reports with `sha256sum -c SHA256SUMS EVIDENCE.SHA256SUMS` in the
   companion's retained directory. Recheck the outer hash after any transfer.
   The DSM INFO checksum covers only the compressed inner package.
2. From the control worktree, run the following fixture test with
   `COMPANION_TEST_SPK` exported to the retained companion's absolute path.
   Require the artifact test to run without a skip.

   ```sh
   python3 -IB tests/quality/check-synology-companion.py -v
   ```

3. The earlier 1.1.0-3 candidate is blocked on this DSM build. Its
   privileged scripts and preflight need `pgrep`. The only copy on this
   host comes from [SynoCLI Monitor](https://docs.synocommunity.com/packages/synocli-monitor/)
   outside the system search path. Leave that boundary intact.
4. Compare the process check in the two packaged scripts and the external
   checker with the reviewed source. Require the same bytes in all three.
   Confirm the system's Awk can split a command line at NUL bytes. Verify
   the isolated check under both restricted paths on the target. It must
   detect the daemon and the exact Bash script invocation even when its
   [process name is truncated](https://man7.org/linux/man-pages/man5/proc_pid_comm.5.html).
   An incomplete scan blocks the operation. A clear scan is a point-in-time
   observation. Recheck the service and processes immediately before a
   separately authorized change. Keep process arguments out of evidence.
5. The selected kernel config disables module versioning. The build lacked
   the kernel's top-level `Module.symvers` and the module is unsigned.
   [Kernel symbol checks](https://docs.kernel.org/kbuild/modules.html) and
   the NAS's module policy need separate attention. Matching the earlier
   module, ELF metadata and vermagic cannot demonstrate a successful load.

## 5F — Prepare the attended companion upgrade

Start with a fresh read-only inventory. This document grants no permission
to install, activate, remove or start anything. Keep an independent LAN
management session open. Confirm DSM web and SSH access, the encrypted
identity backup, its isolated restore and the available package recovery
media. Agree on a recovery path before accepting a package change.

### Verified recovery media

The original `iptables-netfilter-extensions_geminilake-7.3_1.1.0-2.spk`
was recovered from the historical case-sensitive build volume. Its bytes
match the retained NAS installer. This corrects the missing original digest
in the [historical 1.1.0-3 record](../../tests/releases/v1.106.7-r3-companion-1.1.0-3/qualification.json).
Use the following original installer as the recovery reference.

| Item | Value |
| --- | --- |
| Size | 153,600 bytes |
| SPK SHA-256 | `67ac2b042a8f8643ffa42ad63601ad12edc9b458859786cbb81675fdb948611d` |
| Compressed payload SHA-256 | `262ca7d343149bf980ffda5af534b977f532db5199b0312d56561343574a1a95` |
| Installed INFO checksum | `1fde397049fa2705e46130fa094909c6` |

The 163,840-byte recovery rebuild has SHA-256
`229b9e5822cee35045a56758985cef8d2cfc6573ed907653c9eff03730ad69e2`.
Keep it for comparison. Its compressed payload differs. Verify the
[historical Tailscale sideload](tailscale-synology-deployment-rollback.md#select-the-fallback)
separately. Matching recovery media does not establish that DSM will
accept a downgrade.

### Read-only hardware inventory

- Confirm DS920+, Geminilake, DSM 7.4.1-90080, x86_64 and kernel
  `4.4.302+`. Check the boot ID, module metadata reader, module policy,
  systemd properties, both firewall export commands and the checker's
  command options on this DSM. Stop if the kernel requires a signature
  the module lacks. Keep all protections in effect.
- Confirm the exact Tailscale sideload files and saved identity. Require
  one unambiguous Tailscale unit, inactive or failed with no restart
  pending. Block on an active wrapper, daemon, reconciler, PID, socket,
  tunnel interface or outstanding package or bootstrap operation.
- Save both firewall baselines, routes, rules, forwarding and mark settings,
  loaded modules, service properties and all managed paths privately.
  Require `x_tables` and `nf_conntrack` already loaded. Stop for a loaded
  `xt_connmark`, occupied extension path, lock, transaction, unexpected unit,
  drop-in, link or other residue. Include dangling links. Preserve DSM's
  uppercase `libxt_MARK.so`, distinct from the lowercase match.
- Inspect the previous integration independently. The 1.1.0-2 package
  hooks and status alone cannot prove readiness for upgrade. Its saved
  checker is for historical comparison only. With 1.1.0-2 installed, expect
  the 1.1.0-4 preflight to reject the version before reaching the process
  check. Never treat that rejection as evidence that the process scan ran.

### Package upgrade checkpoint

Only after separate approval, use the verified companion SPK for the
attended DSM upgrade. Do not proceed directly to activation. First verify
the installed metadata, controller, package manifest and all eight selected
files. Check the [read-only preflight](../../scripts/nas/check-synology-companion.sh)
against the candidate digest before use. Use Bash with no arguments from a
trusted path that the package cannot change. Capture its output and exit
status. Inspect protected paths only with attended authorization.

| Result | Decision |
| --- | --- |
| `INSTALLED ONLY` (1) | Expected on a clean package-only install with matching files. Stop for activation review. |
| `ABSENT`, `PARTIAL` or `UNKNOWN` (1) | Stop and reconcile the inventory. Preserve any previous integration. |
| `READY` (0) | Static requirements passed. Accept only after the expected activation and live checks below. |
| Anything else | Stop and diagnose the check itself. |

### Privileged activation checkpoint

Activation requires its own approval. Use only the verified root-owned
package `conf/iptables-netfilter-rootctl` through `/bin/sh` for `apply`.
It checks staged bytes against `conf/PAYLOAD.SHA256` before using them.
It publishes the payload under
`/usr/local/libexec/iptables-netfilter-extensions/versions/1.1.0-4`,
selects `current`, installs `/usr/local/sbin/iptables-netfilter-rootctl`
and writes state under `/usr/local/var/iptables-netfilter-extensions`.
It installs the companion unit and the Tailscale
`20-iptables-netfilter-extensions.conf` drop-in under `/etc/systemd/system`,
reloads systemd and starts only the companion. Tailscale must stay stopped.

Require the preflight to return `READY` with complete visibility. Check the
promoted manifest, `ROOT_MANIFEST_SHA256` in `integration.state`, and the
current boot ID and module digest in `module.loaded`. Confirm the live
module, exact links for `libxt_mark.so`, `libxt_connmark.so` and
`libxt_CONNMARK.so` under `/lib/iptables`, and the effective service
`Requires` and `After`. Check the DSM provider and extension path used by
r3. Require live IPv4 and IPv6 parsing for mark, connmark and CONNMARK.
These checks may log or use temporary files. Recheck management access and
the network baseline. Stop here with Tailscale still stopped.

## 5G — Tailscale runtime acceptance

Obtain separate approval for [bootstrap](../package-runtime.md#privilege-model).
Recheck the exact pair, identity, management access, network baseline and
companion readiness immediately before startup. Keep the preflight separate
from [runtime validation](../../scripts/nas/validate-synology-runtime.sh),
which expects a running daemon. Verify actual MARK, mark, conntrack,
CONNMARK, NAT and TCPMSS support, the expected commit and SPK, preserved
node identity and preferences, routes, both firewalls and traffic to the
agreed peer. Use private expectations for identity and peer details.

The r3 startup path changes routing settings before testing rules. Compare
IPv4 forwarding, `net.ipv6.conf.all.forwarding` and
`net.ipv4.conf.all.src_valid_mark` even on failure. Review unexpected
differences before any retry or restoration. Reboot, tagging and release
are separate decisions.

## Recovery by observed state

- **Package only.** Preserve the stopped system. There is no privileged
  integration to remove if the full inventory confirms its absence.
- **Failed or interrupted activation.** Automatic rollback is best effort.
  Compare the controller, versions, links, state, unit, drop-in, module and
  shared dependencies with the original inventory. Preserve any
  `apply.transaction` directory, plan, backups and `runtime.lock` under
  the state directory with their permissions. Never clear a lock, replay
  `apply`, uninstall or run generic removal to repair partial state.
  Authorize recovery for the observed residue only.
- **Verified active integration.** Before an approved reversal, stop
  Tailscale under a separate decision if necessary. Verify no runtime
  consumers or conflicting rules in either firewall. The matching
  controller's `prepare-upgrade` stops the companion and removes its unit,
  drop-in and active state while retaining the selected payload and helper.
  `remove` also detaches the matching current link and helper. Historical
  version directories and shared modules remain. Never flush rules or
  force an unload.

Recheck managed paths, services, modules, firewalls, routes, kernel
settings and LAN access after recovery. Keep Tailscale stopped.
[Package and identity rollback](tailscale-synology-deployment-rollback.md)
requires its own approval.
