# Tailscale Synology DSM deployment rollback

Use this runbook for an attended rollback from the v1.106.7-r3 DSM sideload
candidate. Rehearse on designated DSM hardware. The maintainer approves the
exact fallback installer, the state restore, and each production package or
networking change. Start from a working LAN or out-of-band session and keep it
available throughout. Package Center actions may restart DSM nginx and briefly
interrupt the web UI. Confirm an independent management path before starting.

## Select the fallback

Select the fallback package and state from the record made before deployment.
Identify the current package and compare its full version and both binary
identities with the deployment record. Verify the fallback SPK SHA-256 against
the reviewed record and check its package identifier, full version,
architecture, DSM compatibility and companion dependency. Keep the installed
`iptables-netfilter-extensions` package and its module configuration in place.

For a deployment whose recorded baseline is the historical DSM 7 sideload
`1.98.96-700098098`, use the exact retained installer with this SHA-256.

```text
a8323d98c318c210ce9c3c467ae6ece9a3bf3e13735ee77efc1b855820ddc41d
```

The [published v1.98.96-r2 release](../releases/v1.98.96-r2/PUBLICATION.md)
is `1.98.96-700098097` with SHA-256
`f947a1747521c50edf49baf597cc18b512b3bb009c3b7afe963fa326ef2d6c16`.
Use it as a fallback only when the recorded baseline and the approved state
backup belong to that release. Stop if the recorded or observed identities
conflict, or the exact prior installer is unavailable.

## Capture the rollback backup before deployment

Verify the exact v1.106.7-r3 sideload SPK before changing the installed
package. Its full version is `1.106.7-700106165`. An earlier SPK had the same
filename. Compare the candidate bytes against this SHA-256 and stop on any
mismatch.

```text
ae7d926ad19f895eebae0a7b5a2b0fefe80831b96f0fc7d3c5591604b660cd8f
```

1. For the historical unbootstrapped baseline, verify DSM reports Tailscale
   stopped and disabled, with no `tailscaled`, reconciler, bootstrap approval,
   or active or incomplete package or bootstrap transaction. Keep it stopped
   throughout capture and restore verification. Record the package, privilege
   and ownership, companion version, LAN access, routes, firewall and sysctl
   baseline for the approved rollback.
2. Resolve the package variable directory from the installed package configuration
   and confirm the state path against the daemon's package definition. The
   historical baseline's `tailscaled.state` must be a regular, single-link
   file owned by `root:root` with mode `0600`. Reject symlinks, hard links,
   unexpected file types, and ownership or mode drift. Stop if the path or
   source state cannot be verified.
3. Read the file with administrator privileges. Compress a single-member
   tar with `zstd` and encrypt it with `age` in passphrase mode. Run the
   compression and encryption tools as the operator. Enter a nonempty
   passphrase at the terminal and store it separately. Never write an
   unencrypted archive. Use the designated backup location outside the
   package and create a new root-owned `.tar.zst.age` file exclusively with
   mode `0600`. Verify the file and directory identities without following
   links. Check who can replace or delete files under the DSM share ACL.
   Keep the encrypted backup independently protected against deletion.
4. Read the saved ciphertext back and compare it with the encryption output.
   Record its SHA-256 separately in the restricted operator record. Decrypt
   and decompress the saved bytes, checking each operation. Require the
   original archive bytes and exactly one regular member with the verified
   state path, owner, group, mode and modification time.
5. Restore just that member into an anonymous root-owned file on tmpfs.
   Verify zero directory links and mode `0600`. Compare its bytes and metadata
   with the unchanged stopped source, then close the file. Never start a
   daemon with the test copy. Keep state data, digests, passphrases and
   private backup details out of public evidence. Stop on any failed check.
   When restoring later, verify the ciphertext against the saved checksum
   before comparing the restored file with the authenticated member.

## Rehearse package rollback

The isolated backup restore verifies the identity file. Obtain fresh approval
for DSM uninstall, manual installation or network testing on designated
hardware. Confirm how DSM handles the variable directory and automatic
startup. Keep the fallback stopped until the state is restored. Use isolated
hardware for a rehearsal that handles a copy of a live identity and prevent
it from reaching the tailnet or control plane. Stop if the supported package
workflow, independent access or expected baseline cannot be verified.

## Replace the candidate

1. Obtain approval for the exact removal, install and restore sequence. Before
   stopping the candidate, confirm no package or bootstrap operation is in
   progress. Check the trusted package layout, privilege mode, approval and
   any retained transaction under `conf/root-control/transactions`. Stop on
   unexpected ownership, modes, symlinks or an incomplete transaction.
   Preserve an incomplete transaction and its diagnostic context for attended
   recovery. Keep the active privilege manifest, trusted templates, approval
   marker and transaction files tied to the version that created them.
2. Stop the candidate and verify that `tailscaled` and its reconciler have
   exited. Preserve a separate encrypted copy of the stopped candidate state
   if needed for recovery. Verify the backup before authorizing package
   removal.
3. If the candidate was bootstrapped and the approved sequence calls for
   removing its privileges, use the [r3 removal procedure](../package-runtime.md#removing-administrator-bootstrap).
   Verify the package mode, absent approval and stopped daemon before
   proceeding. Skip bootstrap removal on an already unbootstrapped candidate.
4. Use the reviewed DSM package removal and manual install steps for the exact
   fallback SPK. Leave the companion installed. Stop if DSM rejects the
   package or if the result differs from the rehearsal. Do not force a
   downgrade, edit DSM `INFO` or rewrite package-manager metadata to bypass
   package checks.
5. With all instances of the same identity stopped, verify the fallback's exact
   installed version and binary identities. Resolve the daemon state path
   from the reinstalled package configuration and recheck the package UID and
   applicable ownership. Restore only the verified pre-deployment
   `tailscaled.state` as a regular file in the verified destination with its
   recorded owner, group and restrictive mode.
   Compare the bytes and metadata with the verified backup while the daemon
   is stopped.
   Exclude certificates, caches, PIDs, sockets, legacy backups, logs, bootstrap
   files, package payload and candidate-migrated state. Never run the restored
   identity alongside the candidate or another copy on a different system.

## Verify the restored baseline

- For a previously unbootstrapped, disabled deployment, leave DSM Tailscale
  disabled and stopped. Verify the package-account privilege template,
  `tailscale:tailscale` target ownership, absent bootstrap approval and no
  running `tailscaled` or reconciler. Do not bootstrap or sign in merely to
  check the restored identity. Compare the state with the verified backup
  while the daemon is stopped.
- If the recorded baseline was bootstrapped and running, obtain approval to
  bootstrap and start the fallback using that version's trusted procedure.
  After authorizing a single live instance, verify the daemon UID, LocalAPI,
  node identity, expected routes and netfilter behavior against the baseline.
  For other baseline states, confirm the expected privilege, enabled and
  runtime state before authorizing any start.
- Compare sysctl values to the pre-deployment baseline. For the historical
  unbootstrapped baseline described here, expect `net.ipv4.ip_forward=1`,
  `net.ipv6.conf.all.forwarding=0` and `net.ipv4.conf.all.src_valid_mark=0`.
  Bootstrap removal does not reset these system-wide values. If they differ,
  investigate and obtain approval for the exact corrections before applying
  them. Leave the TUN device and unrelated network or firewall state alone.
- Confirm the companion package and module configuration, DSM web access after
  any nginx restart, LAN management access, and expected routing and firewall
  state. Investigate unexpected rules or routes before changing them. Record
  the artifact checks, state restore verification, service status, and any
  deviations in sanitised evidence.

The bootstrap transaction covers privilege files, approval and package target
ownership. Package replacement, daemon state restoration and the DSM network
baseline each require their own verification. Close the rollback only when the
recorded baseline matches or the maintainer approves a documented deviation.
