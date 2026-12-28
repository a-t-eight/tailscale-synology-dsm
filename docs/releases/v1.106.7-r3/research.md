# v1.106.7-r3 recovery and packaging research

This is a design review of [r2](../v1.106.7-r2/README.md) at
`73e01ac9e07bd2495521894d915cedc286b0f8e2` against Tailscale `v1.106.7`
(`d2641f8fb86254fe12d145ff57e6846603ef0257`).
The [router patch][router] and [package patch][package] identify downstream
behavior. These findings provide no DSM hardware acceptance.

## Repair from current state

The r2 reconciler saves a PID in `/run/tailscale-synology/repair.pending`,
sets netfilter off, then on. Stop removes the marker. A surviving marker
triggers enablement before the preference check. [Tailscale set][set] edits
the [current profile][edit], whose [preferences persist][store].
A crash can strand that profile in `off`. A [profile switch][switch] between
calls can direct the second edit to a different profile. Even a persistent
profile ID cannot distinguish an intentional later `off` from an interrupted
toggle on that same profile.

**Use a dedicated action on the existing LocalAPI debug handler.** The
[client][client] and [handler][handler] already support a write-authorized
POST. [Peer permissions][peer] can include a configured operator. Keep the
action Synology-specific, take no desired mode from the caller and verify
the CLI and daemon build with debug support. The API is internal and may
change on rebase. Repeating `on` can return early in [EditPrefs][edit],
and [engine reconfiguration][engine] skips unchanged router settings.

The daemon [registers its router][register]. Have the router serialize the
check with configuration changes and shutdown. Only repair a running,
wanted profile whose current desired mode is `on`. Honor [`off` and
`nodivert`][modes], including after reboot. A stale marker cannot authorize
a write. If an earlier installation already persisted `off`, leave that
choice to the operator. Recheck after startup and retry partial repairs
even if the cache temporarily says `off`. Verify the optional rules as well
as parent jumps in failure tests.

## Distinguish absence from an unreadable firewall

Follow the [runner's initialization][probe] and [actual installation
loops][tables]. IPv4 needs INPUT, FORWARD and NAT POSTROUTING. IPv6 needs
the filter jumps when IPv6 filtering is available. The runner includes IPv6
POSTROUTING only when both IPv6 filtering and NAT are available. The r2
shell check omits IPv6 NAT. The Go check covers it, but a probe error in
r2 also triggers reconstruction, which can clear existing chains.

Use the runner's enabled tables. Treat failed inspection as unknown and
retry later without rebuilding. [iptables][iptables] assigns exit 4 to
resource failures and reserves 1 for several errors. [go-iptables
v0.8.0][coreos] maps `-C` exit 1 to absence. A successful parent-chain
listing can confirm a missing jump without that ambiguity. Check all
required tables before mutation. Test a missing IPv6 NAT jump alone, IPv6
filter without NAT, a busy lock, and failure after an earlier missing jump.
[Tailscale #11344][nat-report] describes why a procfs-only capability test
missed usable NAT in containers.

## Package lifecycle and TUN

[DSM][scripts] assigns status 0 to running, 3 to stopped, 4 to unknown,
and 1 specifically to a dead program with a remaining `/var/run` PID file.
[SynoCommunity's service script][spksrc] uses 0 and 3 for running and
stopped. A stopped installation awaiting bootstrap should report 3 with
operator guidance. Check partial service health separately. DSM runs the
old stop before the new upgrade scripts and may start the new package.
[Package status][env] may be empty during boot. A [persistent package
directory][fhs] can be package-owned. Avoid adding trusted recovery state
there, consistent with [ADR 0002](../../adr/0002-privileged-bootstrap-trust-boundary.md).

[Linux TUN][tun] is a character device with major 10 and minor 200
([`stat`][stat] hex `a:c8`). Validate a trusted, non-symlink parent and
device identity. Create only a missing node after driver readiness. On
[concurrent creation][mknod], revalidate it. Preserve unexpected paths and
their permissions. The [stock boot task][stock] runs a [separate command][configure]
that changes permissions and capabilities. Keep this fork's
[attended bootstrap](../../package-runtime.md) as its startup authority.
A [DSM 7.0.1 report][tun-report] observed permissions changing on reboot.
Retest startup and reboot on the target model.

## Limit package output

The r2 builder selects x86_64 DSM 7 sideload and DSM 7.2 Package Center
reference targets. The broader target list admits DSM 6 without the
bootstrap payload and a Package Center 7.0 target capped below the
dependency floor. Use the release wrapper with the [candidate input][candidate]
to produce the two pinned x86_64 artifacts. The generic `cmd/dist` inventory
retains other DSM 7 architectures. The r3 legacy gate excludes DSM 6 and
DSM 7.0 Package Center targets. Verify [INFO][info] for `7.3-86009` and
[PKG_DEPS][deps] for `iptables-netfilter-extensions >= 1.1.0-2` in both SPKs.

A direct `cmd/dist` build of the x86_64 DSM 7.2 sideload target uses build
`720106165` and the basename `tailscale-x86_64-1.106.7-720106165-dsm7-2.spk`,
which the Package Center reference also uses. The sideload uses
`privilege-dsm7` for `conf/privilege`. The Package Center reference uses
`privilege-dsm7.for-package-center`. Give direct builds a separate output
directory outside the candidate role outputs. Identify the Package Center
reference by its sealed role and SHA-256.

[SynoCommunity #4713][modules] concerns other hardware and DSM versions.
The [companion record](../v1.106.7-r1/README.md#companion-dependency)
and [support matrix](../../../support-matrix.yaml) bound local claims.
Exact-SPK install, upgrade, rollback, restart, reboot, profile changes and
dual-stack traffic under DSM firewall reload still need hardware evidence.

[router]: ../../../patches/v1.106.7-r2/0001-synology-enable-kernel-routing-and-restore-firewall-.patch
[package]: ../../../patches/v1.106.7-r2/0002-synology-port-DSM-startup-root-bootstrap-and-package.patch
[candidate]: ../../../release/candidates/v1.106.7-r3.yaml
[set]: https://github.com/tailscale/tailscale/blob/v1.106.7/cmd/tailscale/cli/set.go#L176-L282
[edit]: https://github.com/tailscale/tailscale/blob/v1.106.7/ipn/ipnlocal/local.go#L5809-L5854
[store]: https://github.com/tailscale/tailscale/blob/v1.106.7/ipn/ipnlocal/profiles.go#L535-L572
[switch]: https://github.com/tailscale/tailscale/blob/v1.106.7/ipn/ipnlocal/local.go#L8831-L8850
[client]: https://github.com/tailscale/tailscale/blob/v1.106.7/client/local/local.go#L662-L673
[handler]: https://github.com/tailscale/tailscale/blob/v1.106.7/ipn/localapi/debug.go#L164-L197
[peer]: https://github.com/tailscale/tailscale/blob/v1.106.7/ipn/ipnauth/ipnauth.go#L166-L207
[engine]: https://github.com/tailscale/tailscale/blob/v1.106.7/wgengine/userspace.go#L842-L905
[register]: https://github.com/tailscale/tailscale/blob/v1.106.7/cmd/tailscaled/tailscaled.go#L926-L944
[modes]: https://tailscale.com/docs/reference/netfilter-modes
[probe]: https://github.com/tailscale/tailscale/blob/v1.106.7/util/linuxfw/iptables.go#L85-L179
[tables]: https://github.com/tailscale/tailscale/blob/v1.106.7/util/linuxfw/iptables_runner.go#L119-L193
[iptables]: https://man7.org/linux/man-pages/man8/iptables.8.html#DIAGNOSTICS
[coreos]: https://github.com/coreos/go-iptables/blob/v0.8.0/iptables/iptables.go
[nat-report]: https://github.com/tailscale/tailscale/issues/11344
[scripts]: https://help.synology.com/developer-guide/synology_package/scripts.html
[spksrc]: https://github.com/SynoCommunity/spksrc/blob/8a767a1abf2c1a96a55cca69878fe417681c4cb8/mk/spksrc.service/start-stop-status#L182-L190
[env]: https://help.synology.com/developer-guide/synology_package/script_env_var.html
[fhs]: https://help.synology.com/developer-guide/integrate_dsm/fhs.html
[tun]: https://docs.kernel.org/networking/tuntap.html
[stat]: https://man7.org/linux/man-pages/man1/stat.1.html
[mknod]: https://man7.org/linux/man-pages/man2/mknod.2.html
[stock]: https://tailscale.com/docs/integrations/synology
[configure]: https://github.com/tailscale/tailscale/blob/v1.106.7/cmd/tailscale/cli/configure-synology.go#L69-L115
[tun-report]: https://github.com/tailscale/tailscale/issues/3761
[info]: https://help.synology.com/developer-guide/synology_package/INFO_necessary_fields.html
[deps]: https://help.synology.com/developer-guide/synology_package/pkgdeps.html
[modules]: https://github.com/SynoCommunity/spksrc/issues/4713
