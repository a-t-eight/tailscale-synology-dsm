# Package runtime and administrator bootstrap

## Package roles

The release contains the Tailscale userspace binaries, Synology lifecycle
scripts, and the attended administrator bootstrap. Kernel netfilter extensions
are supplied by a separate package.

The Tailscale SPK declares a hard dependency on:

```text
iptables-netfilter-extensions >= 1.1.0-2
```

DSM Package Center must resolve that dependency before installing the Tailscale
package. `iptables-netfilter-extensions` is a separate Synology SPK built with
the [SynoCommunity `spksrc` toolchain](https://github.com/SynoCommunity/spksrc).
It provides iptables and netfilter kernel modules that stock DSM does not expose
to the package and that are required for subnet routing, exit-node operation,
and Tailscale's Linux netfilter backend.

The Tailscale and netfilter-extension packages have separate sources,
toolchains, validation, and hardware-acceptance requirements. A successful
build of one does not validate the other.

## Privilege model

Before Tailscale bootstrap, complete the
[netfilter companion preflight](runbooks/tailscale-synology-companion.md).
Package Center can report success while the companion's privileged integration
is absent. Stop if readiness is incomplete or cannot be verified.

The package is installed with its package-account privilege configuration and
`tailscale:tailscale` target ownership. Full routing and netfilter operation
requires one attended administrator bootstrap.

Run `install` with the root-owned package script.

```text
sudo /var/packages/Tailscale/scripts/tailscale-synology-bootstrap install
```

On the v1.106.7-r3 candidate, use the root-owned package script for both
`install` and `remove` even after bootstrap. Use the linked copy for `status`
only.

```text
/usr/local/bin/tailscale-synology-bootstrap status
```

The status output reports the bootstrap mode, approval and runtime. Use the
trusted package script with root privileges if status needs access to
protected runtime files. After successful bootstrap, check that the active
privilege manifest selects `run-as: root` and retains the `tailscale` username
and group metadata. Confirm the package target and the target bootstrap are
`root:root` and the target bootstrap has mode `0755`. The bootstrap restarts
Tailscale and verifies UID 0.

Expected status when inspected with sufficient privileges.

```text
Privilege mode: root
Bootstrap state: current
Runtime: running, UID=0
```

## Why `sudo` is not sufficient by itself

`sudo` changes the identity of the process that executes a file. It does not
change who controls the file or its directory entries.

A `tailscale:tailscale`-owned bootstrap could technically execute as root when
passed to `sudo`, but the package account could edit or replace that file before
execution. Root would then execute package-controlled content. A root-owned file
inside a package-writable parent is also insufficient because the package
account may be able to rename or replace the directory entry.

A trusted privileged entry point therefore requires:

- root ownership;
- no group or other write permission;
- trusted, non-package-writable ancestor directories;
- validation of the resolved path rather than only the displayed symlink;
- fail-closed handling when ownership, mode, path, or content differs.

The accepted r2 implementation enforces root ownership and safe file modes for
the privileged script and switches the target to `root:root`. Its remaining
directory-boundary limitation is recorded in
[ADR 0002](adr/0002-privileged-bootstrap-trust-boundary.md).

## Runtime implications

The service and Synology package lifecycle run with full NAS root authority
after bootstrap. This enables the required TUN, routing, and netfilter changes,
but a compromise of the daemon, package files, or lifecycle scripts could
compromise the NAS.

Bootstrap restarts Tailscale and updates networking and firewall state. Perform
it from a LAN or out-of-band session independent of the Tailscale connection.

Immediately after bootstrap, `tailscale status` may briefly report
`Tailscale is starting` or `unexpected state: NoState`. Retry after startup has
settled.

## Removing administrator bootstrap

For v1.106.7-r3, run removal from an attended LAN or out-of-band session.

```text
sudo /var/packages/Tailscale/scripts/tailscale-synology-bootstrap remove
```

Removal stops Tailscale, restores the package-account privilege configuration
and `tailscale:tailscale` target ownership, and removes the bootstrap approval.
The package stays stopped. The published v1.98.96-r2 uses the root-owned
package script for the initial `install`. Its procedure allowed the linked
copy to run `remove` after validating its root ownership, mode and match to
the root-owned package script.
[Historical r2 trust boundary](adr/0002-privileged-bootstrap-trust-boundary.md)

On v1.106.7-r3, a failed bootstrap transaction attempts to restore the prior
privilege manifest, approval and target ownership. If recovery fails and a
transaction remains, stop and preserve it for attended recovery. The
transaction covers those bootstrap files and ownership. Deployment rollback
also requires the prior SPK, the prior daemon state and verification of the DSM
network baseline. Follow the [deployment rollback runbook](runbooks/tailscale-synology-deployment-rollback.md)
for that procedure.
