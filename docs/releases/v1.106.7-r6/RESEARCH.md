# DSM firewall and routing review for v1.106.7-r6

**Hold for correction before a product build.** This is a source checkpoint.
The independent stop verifier catches residue. Ordinary teardown and standalone
cleanup can still stop on a legitimate DSM change. The routing path has a
separate boot-time risk. Preserve the stopped installation, approval, recovery
media, existing network policy and companion 1.1.0-4.

## Scope and evidence

This review covers commit `bd1012663391ba5e47e5caa497cec70001deb9e7`
and tree `924e384ecd30451842ed45d3a8b1831c3eea77d0`.
Line references for r6 are relative to that tree. The historical observations
are from r4 on a DS920+ running DSM 7.4.1-90080 with Linux 4.4.302+ and legacy
iptables 1.8.3. No NAS commands or live changes were required for this review.

[Synology lists the DS920+ platform](https://kb.synology.com/en-global/DSM/tutorial/What_kind_of_CPU_does_my_NAS_have).
The [GPL index](https://archive.synology.com/download/ToolChain/Synology%20NAS%20GPL%20Source/7.4-90080) names the release 7.4-90080. Three
Gemini Lake archives matched their published MD5 checksums. A second read
matched the SHA-256 digests below. These are integrity checks on the public
sources. They cannot establish the exact executable builds or proprietary
DSM management software running on the NAS.

| Synology archive | SHA-256 |
| --- | --- |
| [iptables-1.4.x.txz](https://global.synologydownload.com/download/ToolChain/Synology%20NAS%20GPL%20Source/7.4-90080/geminilake/iptables-1.4.x.txz) | `f12c286fa7e0002c4533ba39c387125c30ddee73a30b6fc9d69390f0b587b85a` |
| [iproute2-4.4.x.txz](https://global.synologydownload.com/download/ToolChain/Synology%20NAS%20GPL%20Source/7.4-90080/geminilake/iproute2-4.4.x.txz) | `de723036275c4a11bba2327b0e789c700209a6e437599d4c97900873a0987942` |
| [linux-4.4.x.txz](https://global.synologydownload.com/download/ToolChain/Synology%20NAS%20GPL%20Source/7.4-90080/geminilake/linux-4.4.x.txz) | `b95d1e340b6f135fbbde7044cc93b84b1cd6e55b648954d1c3007cfd97a5cddc` |

The offline check verified 19 selected records against their local indexes
from 5L-F through 5L-H and 5Q-D/E. Two running snapshots agreed. Four stopped
snapshots agreed. The comparison used redacted records, preserving policy
values, rule order and rule digests. It excluded traffic counters. Keep raw
captures, identities and private network details outside the repository.

## Signed checkpoint and replay

The [candidate input](../../../release/candidates/v1.106.7-r6.yaml) has
SHA-256 `4f204d1ed0798da9dec90fb3d0e0e5944898ab7e847ace05f42a48210f94c2d4`.
The 25 signed r5 predecessors and six local r6 commits form a single
parent chain after upstream `d2641f8fb86254fe12d145ff57e6846603ef0257`.
Each original signature verified against the pinned owner key with one
author sign-off. Keep those signed objects. The mail export does not
contain the original Git commit signatures.

| Local export | SHA-256 |
| --- | --- |
| [Series](../../../patches/v1.106.7-r6/series) | `897a2d715312114d95fb687f5db5c5d99d73a96252a2e6921b5d7a759e25d5ff` |
| [Patch checksums](../../../patches/v1.106.7-r6/SHA256SUMS) | `f1d541b9ecea8fa021ccb83d8c476cfd7c362ecde3ac689e1becd61b1d5b7b55` |

Regeneration matched every exported byte. The first 25 mails differ from
the r5 series only in the series length of the subject header. A strict
index replay and the control repository's isolated `git am --3way`
round trip each matched all 31 source trees. The latter also matched
all authors, author timestamps, subjects and sign-offs. The replay used
a temporary patch inventory. No build-result manifest was created. This
qualification is limited to the source.

## Firewall semantics

[Synology's firewall guide](https://kb.synology.com/en-ca/DSM/tutorial/How_do_I_configure_firewall_in_DSM)
documents first matching rule, All Interfaces before the interface's own
rules, then its default action. This is a policy model. The implementation
can return from a DSM chain into another processing stage. In the 5L-F
negative IPv6 trial the two SYNs matched two earlier DROP hits and no tunnel
ACCEPT. With the operator's changed IPv6 policy the same router reached
DSM HTTPS in 5L-G with a verified 200, a matching connection, source RETURN,
delegated jump and tunnel ACCEPT. A RETURN resumes the calling chain.
A physical jump alone cannot prove packet delivery. See
[iptables targets](https://man7.org/linux/man-pages/man8/iptables.8.html).

The [package port resource](https://help.synology.com/developer-guide/resource_acquisition/port_config.html)
can trigger firewall and forwarding reloads on update or release.
The r6 `release/dist/synology/files/resource` references `Tailscale.sc`,
which declares UDP 41641 and disables port forwarding in that service
definition. [Registration](https://help.synology.com/developer-guide/integrate_dsm/ports.html)
does not authorize subnet forwarding. Recheck actual transport listeners,
outer policy and managed paths after package operations.

### Why named listing and cleanup behave differently

In Synology's iptables archive, `configure.ac:2` identifies version 1.8.3.
`SynoBuildConf/build:20–33` enables `SYNO_IPTABLES_CHAIN_CONTROL` and
disables nftables. `SynoBuildConf/install:14–24` installs wrapper programs.
The supplied retry scripts retry resource failures. They cannot turn a
series of separate table observations and writes into one transaction.

- `iptables/iptables.c:1995–2017,2410–2479` and
  `iptables/ip6tables.c:1994–2058` map named built-ins to their
  `DEFAULT_*` equivalents for ordinary operations, including named rule
  listings. With no name the mapping routine returns immediately. The
  listing iterates the real chains at `iptables.c:1161–1210`. This explains
  why the 5G named INPUT check could fail while a whole-table listing still
  showed INPUT. Retain whole-table inspection in both families.
- The vendor path creates missing delegated chains on insertion and can
  report success when deleting from an absent chain. See
  `iptables.c:2308–2338,2434–2459`. Its unique-rule logic can also succeed
  without appending another copy at lines 1850–1866. Check actual rule
  placement, count and effect after each write.
- `iptables.c:2117–2128,2186–2196,2339–2369,2467–2477` recognizes
  `DEFAULT_*` directly. After deletion, when the parent is empty, it
  attempts to remove the corresponding incoming jump and the empty chain.
  The published IPv6 path invokes the same cleanup logic. These operations
  can take place within the original provider invocation. An independent
  reload is unnecessary to explain this particular change.
- `iptables/iptables-save.c:45–94,174–178` enumerates active tables and
  prints backend information separately from the generated table headers.
  The independent r6 inventory, provider check, complete double read and
  rejection of missing evidence remain appropriate. The cleanup provider
  check covers the standalone writer. Qualify the active daemon's writer
  separately.

### Reproducing the observed delta

Using 5Q-D/E's running records, the offline model removed exactly the four
filter jumps and four CONNMARK rules. It then removed only the resulting
empty default parents and their sole incoming jumps as described above.
It left the five populated Tailscale children, the NAT hook and all foreign
rules untouched. The complete projected firewall equalled the recorded
stopped firewall, including the retained rule digests and their order.

| Recorded attachment | Result of removing its managed row |
| --- | --- |
| IPv4 INPUT, IPv6 INPUT and IPv6 FORWARD | Three singleton delegates become empty and can disappear |
| IPv4 FORWARD | Two Docker jumps remain after removal of the third jump |
| IPv4 and IPv6 PREROUTING and OUTPUT in mangle | Four singleton delegates become empty and can disappear |
| IPv4 POSTROUTING in nat | Three foreign rows would remain if the fourth jump were removed. The historic jump remained present |

This is an exact state reconstruction under specified operations. It does
not establish the historic sequence, caller or elapsed time. The single
r4 close path would stop at its first unexpected table, so cannot by itself
account for the entire result. The retained NAT jump advanced by 34 packets
while its conditional MASQUERADE counter stayed zero in 5Q-E. Traversal
alone does not demonstrate source translation.

### Release blocker in this tree

1. `util/linuxfw/iptables_synology_rules.go:318–405` removes the verified
   parent row, expects strict table equality, then empties and deletes the
   child. An additional automatic prune can stop the loop before the child
   is emptied. The standalone path shares this operation in
   `iptables_synology_cleanup.go:90–156`. A fresh plan can hit another
   singleton parent.
2. `util/linuxfw/iptables_synology_connmark.go:359–441` checks only a
   one-row removal on deletion. The insertion logic already accounts for
   creating a delegate. The symmetric deletion case is missing.
3. The existing `TestSynologyStoppedPrunedDefaultInputRequiresFreshRecovery`
   deliberately checks for rejection after the first prune. Its next
   synthetic recovery does not simulate all seven successive vendor
   prunes. A green result is evidence of detection and interruption.
   The residual-state test begins after the four filter jumps and all four
   CONNMARK rules are already gone.

For a future correction, allow either the exact single-row change or the
exact extra removal of that row's now-empty recognized delegate and its
sole unconditional built-in reference. Require unique ownership of the
removed row, a complete pre-read and identical remaining declarations,
policies, references and ordered rules. Derive the expected transition
from the pre-read. Never issue a delete of the DSM parent. Replan from a
fresh complete observation before continuing. Reject any other difference.
Test both outcomes across every filter, NAT and mangle family, including
multiple consecutive prunes, non-empty shared parents, alternate references,
a failed provider call, and interruption before and after each operation.
Keep the independent final verifier and retained transaction on failure.

## Routing and networking

[DSM 7 Network Routing](https://kb.synology.com/en-in/DSM/help/DSM/AdminCenter/connection_network_route?version=7)
distinguishes preferred gateway order, multiple gateways and per-interface
traffic separation. The last setting also affects routing. [Synology VMM](https://kb.synology.com/index.php/en-us/DSM/help/Virtualization/network?version=7)
uses virtual switches. Check the IP-bearing [OVS internal port](https://docs.openvswitch.org/en/latest/faq/issues/)
and its uplink. A link-local next hop on another interface has different
scope even if its printed address and metric match.

### Policy observed on this host

The Gemini Lake kernel source enables multiple routing tables for both
families and the OVS module in `synoconfigs/geminilake`. In the same tree,
`net/core/fib_rules.c:197–242,378–382` and
`net/ipv4/fib_rules.c:135–149` show ordered lookup and source matching.
A rule can continue on a miss, or terminate with a route or an error.
See [ip-rule](https://man7.org/linux/man-pages/man8/ip-rule.8.html).
An earlier matching rule with a usable default can decide a path before
a later table with a more specific route is consulted.

| Priority recorded in 5Q-D/E | Role |
| --- | --- |
| 0 | Local addresses |
| 2 | DSM static table |
| 11, 12, 13 | Three interface tables, each with its own default in both families. Two IPv6 rules at each priority |
| 5210, 5230, 5250 | Marked transport packets try main, then default, then unreachable |
| 5270 | Tailscale table 52 |
| 32766 and IPv4 32767 | Ordinary main and default lookups |

The priority numbers are specific to this host.
The redaction retained table names, masks, priorities and row digests but
omitted the exact source and destination selectors. A [community example](https://serverfault.com/questions/1091243/docker-service-unreachable-on-host-ip-but-works-on-localhost)
shows a similar arrangement with different priority numbers. It cannot
fill in the missing selectors.

The running records contain ten IPv4 host routes and two IPv6 routes in
table 52. The stopped records contain none. Each family lost just the four
Tailscale policy priorities. All other rule digests and their order were
stable. IPv4 routes went from 50 to 39. IPv6 went from 89 to 84, including
the previously attributed local host route. No routes were added. All six
interface defaults and the two main defaults survived the recorded stop.

In r6, `wgengine/router/osrouter/router_linux.go:418–437,1841–1910,2017–2087`
continues interface, policy and route teardown after a firewall failure.
The inherited policy deletion uses priority and table or action and can
omit the mark. The recorded rules show no collision. Require the expected
selectors, unique priorities in the managed slots and an unshared table
52 before relying on those deletions. Keep checking routing separately
from the netfilter verdict. Compare the active lookup for a NAS-sourced
packet, a marked transport packet and transit packets in both directions.

The fork's `cmd/tailscaled/tailscaled.go` and `cmd/tailscale/cli/up.go`
differ from [stock Synology support](https://tailscale.com/docs/integrations/synology).
The trial used kernel TUN and managed netfilter. The saved false
route-acceptance setting controls learning routes from peers. It does
not prevent forwarding to this host's advertised networks.
[Tailscale documents these options separately](https://tailscale.com/docs/features/site-to-site).
Keep the matching lone route advisory at warning level. A successful
application connection to the NAS exercises INPUT. LAN transit remains unverified.

### IPv6 startup risk

The fork's `release/dist/synology/files/scripts/start-stop-status:1169–1216`
writes IPv4 forwarding, IPv6 all-interface forwarding and IPv4 source mark
validation. It does not read before those writes. In the Synology kernel
archive, `net/ipv6/addrconf.c:744–801,5226–5248` applies the all-interface
value to current interfaces and the default for new interfaces, even for
a repeated write of 1. It can trigger `net/ipv6/route.c:2394–2426` to
remove eligible default or autoconfigured routes in affected tables.
The purge excludes interfaces with `accept_ra=2`.

Separately, `include/net/ipv6.h:314–320` and
`net/ipv6/ndisc.c:1134–1251` check RA acceptance, forwarding,
`accept_ra_defrtr` and router lifetime. A zero lifetime withdraws a
learned router. An address can outlive a router under
[RFC 4861](https://www.rfc-editor.org/rfc/rfc4861.html#section-6.3.4).
A global read alone misses per-link overrides. The IPv4 reverse path
also uses the packet mark when configured in
`net/ipv4/fib_frontend.c:325–403`. Source validation and forwarding
authorization are separate.

The prior reboot moved the main IPv6 default from one OVS port to another.
Later, both ports reported `accept_ra=2`. The retained default recorded
no explicit protocol. The kernel identifies autoconfigured defaults as RA
at `net/ipv6/route.c:3162–3169`. The published iproute2
`ip/iproute.c:435–441` normally omits the boot protocol in a plain listing.
The evidence does not identify an RA default or its writer. A sysctl write,
route expiry or DSM gateway selection cannot be singled out from these
samples. No equivalent change occurred during the recorded stop.

For a future change, check all affected interfaces, the default for new
interfaces, routing requirements and the accepted egress before any
write. Skip redundant global writes. If the global value is already 1
and device settings conflict, preserve the individual settings and hold
for a decision. If a change is required, verify actual route selection
and management access afterward. Do not automatically reset shared
settings, force RA acceptance, change Service Order or rewrite the native
default.

## Qualification still required

- Preserve the original administrative LAN session, stopped identity and
  encrypted rollback media. Do not use a package upgrade as cleanup.
  Older private transaction directories still need an administrator
  check under [the r6 procedure](README.md). A clean verifier result
  alone cannot authorize a live change.
- On equivalent isolated hardware with a disposable identity, capture
  timestamped provider results and ordered snapshots at worker exit,
  each managed deletion, tunnel removal, subsequent DSM events and a
  delayed steady point. Cover an already-stopped package, interrupted
  shutdown, rollback, reinstall, firewall reload, restart and cold
  startup with other services active. The six-second separation used
  for two samples is a minimum. A previous r4 restart oscillated before
  matching at 6.51 seconds. A [Synology Docker report](https://github.com/telnetdoogie-labs/synology-docker/issues/134)
  also describes delayed changes. Neither sets a universal upper bound.
- Test DSM policy with one approved allow and one expected deny for
  each relevant family. Preserve [Docker](https://docs.docker.com/engine/network/firewall-iptables/)
  and [libvirt](https://libvirt.org/firewall.html) policies. The trial found
  late IPv4 forward and NAT jumps after reboot. The r5 reboot validator
  still requires first position inside the effective parents. Receipt
  of an HTTP response from DSM cannot waive that check. Never reorder
  another service's rules to satisfy the validator.
- Prove the forward route, ingress, egress, mark, source translation
  when configured and the return path for a separate LAN application
  reached only through the NAS. Test independent LAN access and native
  traffic in both families. Check packet counters with exact connection
  tuples and compare both directions with the original host policy.
- Capture DSM gateway order and policy selections, full per-family
  rule selectors, detailed route protocol and lifetimes, per-link RA
  state, interface events and effective source-specific lookups before
  and after forwarding setup. Compare at boot, after convergence and
  across renewal. A main-table comparison alone cannot certify those
  paths. The previous hardware receipts do not qualify r6 deployment.
