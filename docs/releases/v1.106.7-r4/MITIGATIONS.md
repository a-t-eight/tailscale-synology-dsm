# DSM firewall risks before packaging v1.106.7-r4

**Historical review of `e6eb1a5d4`.** The observations, line numbers and
proposals below refer to that signed source and the contemporary control
fixtures. See the [current source and verification record](README.md) for
the corrective work. The [attended plan](HARDWARE.md) retains the hardware
gates. This review authorizes no build or live change.

| Risk | Decision before the build | Evidence still needed on DSM |
| --- | --- | --- |
| DSM redirects writes | Verify the exact operation and read back its actual parent. | Observe creation and removal through the deployed provider. |
| DSM policy decides a packet earlier | Keep DSM policy order. Record structural and traffic results separately. | Correlate allowed and denied application flows with the intended path. |
| Hooks survive partial rule loss | Compare desired and observed rules before returning success. | Confirm steady-state behavior and recovery after approved lifecycle events. |

## Evidence and limits

The [5G comparison](../../../tests/releases/v1.106.7-r3-companion-1.1.0-4/qualification.json)
records three IPv4 and two IPv6 children, zero jumps and zero connection-mark
rules. Named INPUT reads failed in both families. The provider could list the
full table. Earlier successful hardware captures had jumps in `DEFAULT_*`.
The explanation inside Synology's binary remains unknown.

On Docker-01 the signed tip was `e6eb1a5d43427eb9085a52977a5f3a69e9b8db02`.
Temporary Go test overlays used the pinned toolchain, existing mocks and
`TS_DEBUG_DISABLE_SRC_VALID_MARK=true`. No system firewall was exercised.
The [validator](../../../scripts/nas/validate-synology-runtime.sh) and
[fixtures](../../../tests/quality/validate-synology-runtime.py) matched
the following SHA-256 digests at the time of the experiment. The links
lead to the current files.

- Original validator `417f192a09df4179316c2d5cc4cf399a88b8267fb24a89aee0df628286c054cd`
- Original fixtures `8e3bf95df4b72fd9c2474e26655e4a2e6d4168c04930a66a7ce601e4c00ca8d7`

1. Starting from the healthy setup in
   `wgengine/router/osrouter/router_linux_test.go:566–632`, keep every jump
   and confirm the repair flag is clear. Remove one mock
   row, reconcile twice without calling Set again, then restore the fixture.
   In **9 of 9 cases** both calls returned success and the row stayed absent.
   The IPv4 cases were subnet MARK, stateful DROP, SNAT, UDP port, loopback,
   CGNAT DROP and connection-mark save and restore. The ninth was IPv6 save.
   The mock restore row has a simpler match than production. This experiment
   tests the router's decision, independent of kernel syntax.
2. The next experiment passed 13 synthetic layouts through the signed Go
   hook reader using fake providers and through the shell validator using
   its offline harness. The Go reader saw filter and NAT only. It reported
   complete attachments in every case except the missing jump.

| Change from the healthy fixture | Count | Validator result | Required interpretation |
| --- | ---: | --- | --- |
| None | 1 | Accept | Positive control |
| Missing jump or duplicate exact save | 2 | Reject | Preserve both checks |
| Missing MARK, active SNAT, IPv4 save, IPv6 restore or enabled stateful DROP | 5 | Reject | Worker must also detect each loss |
| Remove UDP or change 41641 to 41642 | 2 | Accept | Compare with the actual desired per-family port, which can be zero |
| Replace the CGNAT DROP pair with RETURN | 1 | Accept | Bind to the effective node capability |
| Append a second save with overlapping `--ctmask 0xffff00` | 1 | Accept | Report ambiguity, preserve both rows and stop |
| Put an unconditional DROP inside the earlier INPUT_FIREWALL chain | 1 | Accept | Structural evidence alone cannot certify traversal |

These gaps established the regression cases for the correction. Preserve
the original signed tip for comparison.

## Exact DSM writes and removal

The [pinned upstream router](https://github.com/tailscale/tailscale/blob/d2641f8fb86254fe12d145ff57e6846603ef0257/ipn/ipnlocal/local.go#L6971-L6974)
forces netfilter off on DSM. The [usual Linux on mode](https://tailscale.com/docs/reference/netfilter-modes)
aims for early evaluation. This fork deliberately preserves DSM policy
before its hooks. Keep Tailscale as the sole writer of its own rules. Keep
companion 1.1.0-4 responsible for extensions and kernel readiness only.
[SynoCommunity #4713](https://github.com/SynoCommunity/spksrc/issues/4713)
documents kernel and userspace dependencies. [synology-docker #134](https://github.com/telnetdoogie-labs/synology-docker/issues/134)
reports redirected writes and disappearing jumps on another DSM setup.
These reports motivate tests and do not guarantee behavior on this NAS.

- **Preflight parity.** Match `util/linuxfw/iptables_runner.go:591–624` in
  `release/dist/synology/files/scripts/start-stop-status:811–835` and the
  router fake at `router_linux_test.go:1470–1514`. Restore needs
  `-m connmark ! --mark 0x0/0xff0000` in addition to conntrack and the
  uppercase target. Exercise the exact save and restore arguments in the
  existing disposable, unreferenced chain pattern per required family.
  This is a future write test. It cannot prove built-in placement. Keep
  the current boot, extension, provider and kernel checks independent.
- **Observe before deciding.** Use the daemon's selected executable and
  bounded wait for complete filter, applicable NAT and required mangle
  listings. Compare the resolved provider, version, namespace and enabled
  families with the independent validator. Avoid probing absent optional
  tables just to discover them. A failed, ambiguous or incomplete observation
  stops writes. [go-iptables v0.8.0 Exists](https://github.com/coreos/go-iptables/blob/v0.8.0/iptables/iptables.go#L179-L195)
  maps exit 1 to absence. It cannot establish absence alone on DSM.
- **Verify exact placement.** Extend the r4 direct or unique delegated
  parent check in `util/linuxfw/iptables_synology.go:55–314` to mangle
  PREROUTING restore and OUTPUT save. Check both match and target, state,
  masks, count, relative ordering and any competing mark writes. Re-read
  after every change. Stop on success without progress, disagreement with
  an independent export, a shared delegate, concurrent change or a duplicate.
  Never try both parents in succession. Track the verified physical parent
  for removal and rediscover it after reload. Never delete a foreign row.
- **Check rendered syntax.** The companion recipe pins [iptables 1.8.3](https://www.netfilter.org/projects/iptables/downloads.html).
  Its source archive matched SHA-256 `a23cac034181206b4545f4e7e730e76e08b5f3dd78771ba9645a6756de9cdd80`.
  `extensions/libxt_CONNMARK.c:500–542` emits nfmask then ctmask for
  revisions 1 and 2. Preserve [both masks](https://man7.org/linux/man-pages/man8/iptables-extensions.8.html)
  and the nonzero guards. Compare parsed values and accept equivalent
  rendering only when supported by fixtures. DSM output still needs a sample.

## Repairing individual rules

The early return at `wgengine/router/osrouter/router_linux.go:878–884`
and the post-write check at lines 896–905 both ask only about hooks.
Keep the current router lock, worker and backend guards. Apply the
[controller pattern](https://kubernetes.io/docs/concepts/architecture/controller/)
and [periodic detection of external changes](https://kubernetes.io/docs/reference/networking/virtual-ips/#syncperiod)
inside that loop. A second firewall writer would introduce conflicting
decisions. Preserve intentional off and nodivert behavior.

1. Derive the required ordered rules from the effective router configuration,
   addresses, interface, active families and desired UDP ports. Obtain
   SNAT, stateful filtering and CGNAT behavior from the same inputs as
   `ipn/ipnlocal/local.go:6952–6969`. Share rule constructors with the
   writer. Preserve the independent shell check. Let it compare against
   trusted expected inputs for the trial, reporting unknown if a required
   value cannot be established. Never infer intent from the observed rules.
2. Distinguish the following outcomes before any mutation. Recheck the
   affected table against the reviewed snapshot immediately before writing.
   A router mutex cannot exclude DSM writers between commands.

   | Observation | Action |
   | --- | --- |
   | Exact expected state | Return success with zero writes. |
   | One provably missing owned rule with unambiguous placement | Restore only that rule at its expected position. For mangle-only loss leave filter and NAT untouched. |
   | Missing hook or wholly lost owned chain | Use the guarded attachment path. Preserve the existing empty-chain constraint for hook installation. Reconstruct only proven owned state. |
   | Unexpected child contents, overlapping marks, ambiguous ownership or policy order | Report degraded health. Preserve the observed state for review. |
   | Error, lock timeout, concurrent change, incomplete read or unknown capability | Report a failed observation. Make no further changes. Observe again on the next normal cycle. |

3. Read back the complete owned state. A repair succeeds only when the
   required rows match. Following partial failure, re-observe before retry
   and avoid a blind rebuild. Never flush a shared table. The next healthy
   cycle must issue zero writes. A failed port change also needs a retained
   desired port separate from the last installed port.
4. Keep worker progress and rule correctness independent. Use the existing
   failure counter and return status. Report a sanitized family, table and
   reason on failure. Retain the current interval initially. Measure lock
   contention and elapsed time on DSM. The worker sleeps **after** each
   request, so 30 seconds is the configured delay. Recovery also
   includes request time. A 35-second sample with no completion remains inconclusive and blocks acceptance.
5. Verify teardown by fresh observation. `router_linux.go:410–425` can
   skip mark removal after a hook error or log a deletion error.
   `util/linuxfw/iptables.go:334–350` covers hooks and children only.
   Surface failed or unverifiable removal. Preserve independent route
   cleanup. Compare both exports, policies and [source mark settings](https://docs.kernel.org/networking/ip-sysctl.html)
   with the pre-start baseline. Never infer cleanup from process exit.

## Proving packet traversal

Use this matrix only at the approved [attended traffic checkpoint](HARDWARE.md#separate-attended-checkpoints).
[TUN traffic encounters the DSM firewall](https://tailscale.com/docs/integrations/synology#adjust-synology-firewall-settings).
[DSM applies the first matching rule](https://kb.synology.com/en-af/DSM/help/DSM/AdminCenter/connection_security_firewall?version=7),
checking shared rules before interface rules and defaults. An earlier
accept can bypass a valid jump. An earlier drop can prevent delivery.
Review actual DSM and Docker rule order. Keep existing policy intact.

[Tailscale DISCO](https://tailscale.com/docs/reference/ping-types) reports
peer discovery paths, including relays. `tailscale ping --tsmp` exercises
WireGuard before [access checks](https://tailscale.com/docs/features/tailnet-policy-file/manage-tailnet-policies#debug-access-control-policies)
and bypasses both host IP stacks. OS ping tests ICMP only. A
[DSM 7.1 user reported](https://github.com/tailscale/tailscale/issues/5048)
successful DISCO and failed OS ping. That historical report cannot establish r4 behavior.

Agree privately on each peer, listener, port, direction and expected
policy result. Test IPv4 and IPv6 independently where applicable.
Pin the destination address, preserve TLS hostname verification and
use a fresh TCP connection for each application request.

| Approved case | Evidence required |
| --- | --- |
| Peer to NAS tailnet address | Confirm the NAS listener received the request and the peer received the expected response. Check `INPUT` and `ts-input`. |
| NAS to peer | Initiate from a host application. Verify the selected tunnel route, `OUTPUT`, peer receipt and reply through `INPUT`. |
| Peer through NAS to a separate LAN host, only for an approved subnet router | Verify [route selection and grants](https://tailscale.com/docs/reference/route-injection), tunnel ingress, LAN egress, `FORWARD`, `ts-forward` and the reply. Check the [source seen by the target](https://tailscale.com/docs/features/subnet-routers?tab=linux). Expect the NAS egress address with SNAT or the original source and a working return route without it. |

Correlate timestamps and flow identifiers with before/after rule counters,
including `ts-postrouting` where applicable. [NAT evaluates new connections](https://man7.org/linux/man-pages/man8/iptables.8.html).
Never reset counters. Background traffic can move them. Record delivery
and hook traversal separately. Leave ambiguous paths unverified and stop
on unexpected access. Retain only sanitized findings.

Use the independent LAN management path throughout. Verify name resolution
separately. Use [read-only packet and byte counters](https://man7.org/linux/man-pages/man8/iptables-save.8.html)
on already active tables without clearing them. Require evidence for the
specific flow at the selected Tailscale hook. When delivery succeeds via an
earlier ACCEPT, record the hook as unproven. A timeout alone cannot localize
a denial. Include an approved expected-deny case in an isolated trial, with
a known healthy listener and attribution to the intended policy layer.
[NIST SP 800-41 Rev. 1, section 5.3](https://nvlpubs.nist.gov/nistpubs/legacy/sp/nistspecialpublication800-41r1.pdf#page=40)
recommends checking both intended outcomes in a representative test network.

## Decision sequence

1. **Before packaging**, test the corrected source with isolated fake
   providers. Include direct and delegated paths, DSM redirection during
   insertion, a lying success status, foreign rows, partial writes, a
   concurrent reload, errors in a later family, and remove twice. Check
   the first repair result and the next no-write cycle. Assert identical
   surrounding DSM and Docker rows and policies. Preserve r3 and this tip.
   Append signed changes on the unaccepted work branch and regenerate
   the full series and evidence before seeking a build decision.
2. **After build and integration approval**, prefer a matching disposable DSM
   environment. A generic Linux namespace can validate Linux semantics but
   cannot certify Synology redirection. Without a matched lab, carry the
   residual risk to a separate attended decision. Do not add a synthetic
   live filter jump or deliberately delete production rules to test recovery.
3. **At the [attended checkpoints](HARDWARE.md#separate-attended-checkpoints)**,
   record structural, worker and delivery outcomes independently after
   startup and in steady state. Repeat after any separately approved reload
   and restart. A route, peer or family outside the approved profile is
   untested. Do not advertise new routes or broaden access to obtain a pass.
   Any failed or unknown required check holds acceptance. Preserve evidence
   and follow the separately authorized [rollback procedure](../../runbooks/tailscale-synology-deployment-rollback.md).
   No reboot or release follows automatically.
