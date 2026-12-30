# Reboot acceptance for Synology v1.106.7-r5

This candidate remains unaccepted. Keep the companion at `1.1.0-4`.
The [candidate input](../../../release/candidates/v1.106.7-r5.yaml) pins
the preceding signed source. No change to the accepted release, NAS
configuration or DSM gateway policy follows from this analysis.

## What the r4 reboot established

The companion became active 69 seconds into the boot. Tailscale followed at
113 seconds, Virtual Machine Manager at 180 and Container Manager at 187.
The daemon reported `DSM IPv4 filter changed during reconciliation`.
The worker recorded seven failures. Its count of completed requests rose
from 53 to 64 without another failure, while the daemon still reported
the error 611 seconds into the boot. Both structural observations passed
45 checks. All four direct IPv4 and IPv6 endpoint tests passed.

Those observations answer different questions. The worker log records
transitions and cannot identify the cause of each failed request. The unit
timestamps do not identify which process changed the firewall. An HTTPS
response from DSM exercises local delivery. It cannot prove forwarding
or source NAT for a separate destination. Keep raw topology, saved state,
peer details, firewall exports and daemon output in private evidence.

## 5M-A and 5M-B · Changes between reads

The exact error path matters. The [r4 child loop](https://github.com/a-t-eight/tailscale-synology-dsm/blob/ee4d1f74e323ba099e5d53a311b99faa0d4acdb9/util/linuxfw/iptables_synology_rules.go#L238-L273)
adds the child name when a mutation fails. The final cross-table check
returns the unadorned error produced by the
[comparison with a fresh listing](https://github.com/a-t-eight/tailscale-synology-dsm/blob/ee4d1f74e323ba099e5d53a311b99faa0d4acdb9/util/linuxfw/iptables_synology_rules.go#L476-L503).
The latter matches the recorded router message. A complete reproduction
must exercise a successful write, successful immediate readback and a
subsequent change to an unrelated row before the final check.

The [xtables lock](https://man7.org/linux/man-pages/man8/iptables.8.html)
covers a command invocation. It cannot make several provider calls one
transaction. On a qualifying conflict, bound the extra attempts, read
the actual state again and recompute the missing work. This follows the
[client-go conflict retry pattern](https://github.com/kubernetes/client-go/blob/master/util/retry/util.go#L63-L106)
without adding that library. A stale plan, a provider error, an
unverified write or a changed ownership boundary must never authorize
another mutation. Preserve evidence of unresolved failures.

[DSM service dependencies](https://help.synology.com/developer-guide/synology_package/INFO_optional_fields.html#field-name-start_dep_services)
and [systemd ordering](https://www.freedesktop.org/software/systemd/man/latest/systemd.unit.html#Before=)
coordinate startup. [Network readiness](https://www.freedesktop.org/software/systemd/man/latest/systemd.special.html#network-online.target)
is a one-time condition. None promises stable firewall tables during
later package starts and reloads. Avoid new hard dependencies on optional
Docker or VMM packages and avoid guessing a safe startup delay.

## 5M-C · Router health

[Upstream v1.106.7](https://github.com/tailscale/tailscale/blob/v1.106.7/wgengine/userspace.go#L784-L889)
caches the requested configuration and publishes the router result only
when that configuration changes. Repeating an identical request may
perform no work. [Router health](https://github.com/tailscale/tailscale/blob/v1.106.7/health/health.go#L521-L530)
covers the whole router. The [r4 periodic call](https://github.com/a-t-eight/tailscale-synology-dsm/blob/ee4d1f74e323ba099e5d53a311b99faa0d4acdb9/ipn/ipnlocal/local.go#L8452-L8478)
can return success when the mode is inactive.

Only a complete verification for the still-current managed configuration
can retire the exact failure it repaired. Preserve errors from routing,
address assignment, other stages, superseding changes and mixed results.
Test both possible orders of health publication and repair. Keep the
worker's cumulative failure count as separate boot evidence.

## 5M-D · Forwarding and source NAT

The trial found the forwarding jump in slot three after the Docker jumps
and the source NAT jump in slot four after libvirt and two scoped
masquerade rules. Before reboot both jumps were first inside their DSM
delegates. Preserve DSM's outer policy and all foreign rows. Require
the approved first position within the effective parent for this trial.
An unexpected position holds qualification. Never repair it by moving
a jump ahead of an operator policy.

[Tailscale's general guidance](https://tailscale.com/docs/reference/netfilter-modes)
favours early evaluation. Its [pinned iptables runner](https://github.com/tailscale/tailscale/blob/v1.106.7/util/linuxfw/iptables_runner.go#L126-L160)
can leave an existing jump in place. An early verdict can prevent the
[forwarding mark](https://github.com/tailscale/tailscale/blob/v1.106.7/util/linuxfw/iptables_runner.go#L217-L243)
from reaching the [SNAT rule](https://github.com/tailscale/tailscale/blob/v1.106.7/util/linuxfw/iptables_runner.go#L420-L431).
[Docker](https://docs.docker.com/engine/network/firewall-iptables/) has
its own forwarding policy, including operator rules and post-DNAT
destinations. [libvirt](https://libvirt.org/firewall.html) can perform
source NAT for a guest network. [Community reports](https://github.com/tailscale/tailscale/issues/13754)
describe changed source attribution in different startup orders, with
different expectations about the correct source. They illustrate the
risk without establishing an outcome on DSM.

For a future attended test, record the complete tables and approved
expected decisions. Use fresh connections. Compare the selected route,
the original and translated tuples, raw PREROUTING, nested jumps, returns,
marks, final verdicts, destination-observed source and the return path.
Check a permitted flow and a separately approved expected denial. Cover
a routed LAN destination separately from the NAS. Qualify published
Docker ports, direct container traffic, guest networks and exit-node use
only where explicitly in scope. Shared counters alone cannot prove which
rule handled a connection. Keep a hold if any required path is unproven.

## 5M-E · Native IPv6 egress

The r4 evidence showed one main IPv6 default in each sample. Both links
were up. The printed link-local next hop and metric 1024 were unchanged,
but the egress device changed. The evidence cannot establish a simultaneous
tie, a route writer or the intended default. [RFC 4007](https://www.rfc-editor.org/rfc/rfc4007.html#section-6)
explains the scope of link-local addresses. [RFC 6724](https://www.rfc-editor.org/rfc/rfc6724.html#section-5)
explains how egress can affect source selection. An unchanged tailnet IPv6
address and successful application traffic do not resolve this difference.

For a separately authorized observation, record [DSM service order and
multiple gateways](https://kb.synology.com/en-global/DSM/help/DSM/AdminCenter/connection_network_route?version=7),
the active network profile and per-interface IPv6 mode. Compare defaults,
routing rules, route protocol, preference, lifetime and neighbor state
before and after the event. Check the actual kernel's available
[RA controls](https://www.kernel.org/doc/html/latest/networking/ip-sysctl.html)
including forwarding, `accept_ra` and `accept_ra_defrtr`. Do not assume a
new kernel's metric knob exists on DSM. Compare [route lookups](https://man7.org/linux/man-pages/man8/ip-route.8.html)
with and without the approved source, and the appropriate interface and
mark for forwarding. Record the result before and after services settle.

A [Synology community report](https://community.synology.com/enu/forum/1/post/162145)
describes a similar gateway change on reboot. It establishes no specific
IPv6 cause. Retain the original baseline and hold on device drift.
Any DSM routing change or decision to accept a new baseline requires
the operator's approval.
