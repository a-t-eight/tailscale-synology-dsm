# Synology v1.106.7-r6 source corrections

**Local source qualification only.** Keep the candidate unaccepted.
No r6 package, hardware acceptance, live cleanup or release is recorded here.

## Checkpoints

The [5R-F analysis](RESEARCH.md) covers product `bd1012663391ba5e47e5caa497cec70001deb9e7`.
Its 31 original mails are preserved at control commit
`bec2e6115ccf8a0f7a86cfbca00efe77a95d5982`. The corrected work branch
extends those commits without modifying them. The [candidate input](../../../release/candidates/v1.106.7-r6.yaml)
and the accepted operational manifest are unchanged.

| Item | Verified value |
| --- | --- |
| Pinned upstream | `d2641f8fb86254fe12d145ff57e6846603ef0257` |
| 5R-G and 5R-H firewall cleanup | `189b97d6d1a704cc011814dcf5a96731397476e7` |
| 5R-I routing | `98002ff4a51aa57e3a5574e3030de51b5c0c9277` |
| 5R-J shutdown and final product commit | `337bd431393e425f8ca544c27142d104829cff33` |
| Final product tree | `c34fc48d479a44f337b989eadc4080c86f8184e8` |
| [Mail inventory](../../../patches/v1.106.7-r6/series) SHA-256 | `aa41abf52a71db84cd4c07aec95491a089e7c52a847604b0c1b36cd75c69248b` |
| [Patch checksums](../../../patches/v1.106.7-r6/SHA256SUMS) SHA-256 | `a2cbe91aa791652ace6acdbe112450abf28e0949c6d339fb3649254cd58c3781` |

## Firewall deletion

The new fixture reproduces the first IPv4 filter mismatch on the original
checkpoint. In the Gemini Lake [provider source](https://global.synologydownload.com/download/ToolChain/Synology%20NAS%20GPL%20Source/7.4-90080/geminilake/iptables-1.4.x.txz),
`iptables/iptables.c` lines 2339–2369 and 2467–2477 and the IPv6 command
path allow pruning within a deletion. The provider can also report success
when a chain is already missing. Recheck the entire table.

The daemon and standalone cleanup accept exactly the owned row deletion.
For a singleton DSM delegate the only additional permitted change is loss
of the empty declaration and its sole unconditional jump from the matching
built-in chain. No explicit delete targets a DSM chain. Other declarations,
policies, row contents and order must survive. A provider failure still
ends the plan. Even when a write took effect, recovery must start from a
new observation. The daemon also retains its initial mangle snapshot across
filter and NAT changes.

The dual-family fixture checks seven automatic removals and preserves
the two shared parents, including Docker and VMM rules. IPv6 NAT is a
separate optional case. The interruption matrix stops before and after
each of 35 writes with that option present. The historical projection
again reproduced the saved stopped state from two matching running and
four matching stopped records. Its 27 negative controls rejected changed
policy, extra rows, extra references and removal of shared parents.
The projection uses recorded rule identities. The tests use synthetic
rules. Neither establishes the order or caller of the original operations.

## Routing when starting a stopped package

The subject of `98002ff4a` mentions stop cleanup. The guard runs when
starting a stopped package, ahead of daemon startup and its cleanup. It
leaves the running-instance path and the stop handler unchanged.

The stopped startup path checks the routing policy for each available
family before enabling shared forwarding. It reads all rules. It checks
numeric table 52 separately and resolves names from the table alias
files. An occupied priority (5210, 5230, 5250 or 5270), a jump to one
of these priorities, a table 52 lookup, a nonempty table 52 or uncertain
evidence holds startup. A matching residual row alone proves no ownership.
The earlier DSM rules and repeated priorities are allowed. The synthetic
fixture uses representative selectors and table names. The historical
data does not include every selector or alias mapping.

The [vendor iproute2 source](https://global.synologydownload.com/download/ToolChain/Synology%20NAS%20GPL%20Source/7.4-90080/geminilake/iproute2-4.4.x.txz)
in `ip/iprule.c` lines 152–154, 192–199 and 243–273 and `lib/rt_names.c`
lines 345–401 explains alias output and unresolved jumps. An interrupted
dump can report a diagnostic while returning success, as seen in
`lib/libnetlink.c` lines 269–313. In the [Gemini Lake kernel](https://global.synologydownload.com/download/ToolChain/Synology%20NAS%20GPL%20Source/7.4-90080/geminilake/linux-4.4.x.txz),
`net/core/fib_rules.c` lines 391–405 binds an unresolved jump when its
target appears. An empty priority slot can already have such a reference.

The guard checks forwarding on existing interfaces and the default for
new interfaces. It avoids redundant global writes. It holds a requested
IPv6 transition that could suppress router advertisements on enabled
non-loopback links or break renewal of a dynamic or ambiguous default.
It verifies changes against the interface settings, policy rules and
native IPv6 defaults. It leaves RA policy and [DSM Service Order](https://kb.synology.com/index.php/en-us/DSM/help/DSM/AdminCenter/connection_network_route?version=7)
under administrator control. The final priority and table
checks run again after netfilter probes and before the daemon starts.

Kernel `net/ipv4/devinet.c` lines 1995–2022 and 2083–2121 propagate a
changed IPv4 forwarding setting, change redirect handling and can disable
large receive offload. IPv6 has distinct behavior even on repeated writes,
as detailed in the [vendor analysis](RESEARCH.md#ipv6-startup-risk).
These checks cannot make independent sysctl writes atomic. A later failure
may leave earlier changes in effect. Preserve the original settings and
review any difference over independent management access. Never reset
shared settings automatically. A passing preflight cannot establish
effective egress, exclude subsequent changes by another service or prove
ownership at a later policy deletion. The underlying router deletion
semantics are unchanged.

## Shutdown observation

The ordinary DSM stop and the standalone read-only check retain a fast
verdict. Reinstallation over an approved payload, removal and rollback
after an attempted start require a separate settled verdict. The bootstrap
checks approval and process absence before and after the command. Each
observation includes two matching complete reads of the active legacy
tables. Counters and timestamps can change. Rule order, declarations,
policies, family presence and inventories matter.

The private verifier waits one second between observations and requires
at least 11 matching observations spanning at least ten seconds. A clean
change or a gap over three seconds restarts the window. Residue, a provider
error, or an inconsistent or incomplete read fails the check. A 30-second
monotonic deadline limits observation. The outer 35-second timeout has a
two-second kill grace period. The exact verdict and a zero status are both
required. A fast clean result cannot substitute.

The earlier r4 trial observed changes until 6.51 seconds. An independent
[DSM Docker report](https://github.com/telnetdoogie-labs/synology-docker/issues/134#issuecomment-6913634316)
also describes delayed interface processing. The thresholds are candidate
settings. They cannot bound DSM scheduling, rule out a change between
samples or establish continuous process absence. Settling after an external
change still requires comparison to the intended host policy.

## 5R-K and 5R-L verification on Docker-01

- Pinned Go 1.27.4 passed 73 focused top-level tests and 409 subtests
  across nine packages. A separate race run passed 24 tests and 132
  subtests. The full non-root linuxfw suite and the dispatcher tests
  with `ts_omit_iptables` passed. Formatting and focused vet passed.
- All ten synthetic shell suites passed, including 64 routing cases and
  44 bootstrap cases. The latter include watchdog expiry, an already
  stopped instance, invalid verdicts, and approval and process changes.
  Shell syntax, ShellCheck, actionlint and the product diff scan passed.
- The offline control tests passed 21 rollback, 19 reboot, 54 runtime
  and 25 companion cases. These exercise local records and fixtures.
- Independent review covered deletion, shutdown, routing and bootstrap.
  The routing review reproduced a previously unhandled jump to an
  unoccupied priority and loss of future router advertisements with no
  current default. Both are covered in the corrected fixtures.
- These checks use temporary test executables. Tests that construct
  release artifacts and hosted validation are outside this checkpoint.

The upstream tag and scoped SSH key verified. All 34 original product
commits form one linear stack with the expected owner signature and one
matching author sign-off each. Regenerating the [series](../../../patches/v1.106.7-r6/series)
matched every mail byte. The first 31 differ from the previous export
only in the total on each subject line. A strict index replay and the
control repository's isolated `git am --3way` replay reproduced all
34 trees. The latter also matched subjects, authors, author timestamps
and sign-offs. Preserve the signed originals. Mail replay does not
recreate Git commit signatures.

## Holds and recovery

Keep companion `1.1.0-4` unchanged. Its retained SPK SHA-256 is
`73e53edc36ebd30af803c34d985df8c3501c8b227b8bb4033ee2cd245b0641f9`.
No testing here grants authority to clear existing r4 residue, remove
approval or start a service. Preserve the stopped identity and its
independent encrypted recovery copies.

Before any release, complete the [hardware gates](README.md#remaining-lab-gates)
on an equivalent isolated system. Check actual provider output and timing,
normal and interrupted shutdown, restart and reboot, native egress and
policy routing, both permitted and denied traffic, and a forwarded LAN
application with its return path. A DSM application response alone cannot
qualify forwarding. To set the correction aside, leave the signed branches
intact and use the 5R-F commits above as the historical comparison point.
No infrastructure rollback is needed for these local changes.
