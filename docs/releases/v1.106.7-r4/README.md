# Tailscale Synology DSM v1.106.7-r4

**Unaccepted local source.** Product and SPK builds, hosted checks,
integration and DSM runtime qualification remain pending. The
[candidate input](../../../release/candidates/v1.106.7-r4.yaml) plans
the revision. A build identity and release authorization do not yet exist.

| Field | Verified source |
| --- | --- |
| Tailscale tag | `v1.106.7` |
| Annotated object | `6e0a772fa5d9d98389f6d118a464d6e7a571eb9d` |
| Upstream commit | `d2641f8fb86254fe12d145ff57e6846603ef0257` |
| Predecessor | `597aefc4008074c716be4e98a58f100885aa7cb4` |
| Predecessor tree | `714280ee23faf32d22ee4c900f613651b0c61a23` |
| Local work branch | `work/v1.106.7-r4-synology` |
| Signed tip | `ee4d1f74e323ba099e5d53a311b99faa0d4acdb9` |
| Tip tree | `117a86258bc1cebfbb0fe21c313be6b785479154` |
| Planned DSM 7 sideload | `1.106.7-700106166` |
| Planned Package Center reference | `1.106.7-720106166` |
| Separate Geminilake companion | `1.1.0-4`, signed commit `7decdf4e550b9cf448b8fc28e37ae844b8963c60` |
| Retained companion SHA-256 | `73e53edc36ebd30af803c34d985df8c3501c8b227b8bb4033ee2cd245b0641f9` |

## Why this revision exists

The earlier deployment exposed a DSM difference between listing a whole
iptables table and requesting a named built-in chain. The release preflight
already had a regression case. In r3 the daemon used a named query during
hook installation and periodic repair. Both families rejected the INPUT
query even though the full listing showed the policy. Five declared child
chains and no attached jumps still passed the former child-listing checks.
The r3 hardware trial failed. The companion had already passed
its separate readiness check.

## Scope and failure handling

- Startup exercises the exact guarded connection-mark save and restore
  arguments in disposable chains. The DSM 7 preflight requires a provider
  supporting a five-second lock wait and checks the complete required
  listings before probing. Filter support requires mangle. IPv6 NAT is
  independent. The DSM runner uses the kernel table inventory and avoids
  activating optional IPv6 NAT during discovery.
- The Go runner compares live filter, NAT and mangle listings with the
  effective router configuration. It tracks desired UDP ports separately
  from the last verified values. The managed IPv4 input chain places the
  CGNAT policy before the UDP exception regardless of port event timing.
  Deliberate off and no-divert modes stay outside periodic managed repair.
- A missing rule in an attached child gets a targeted insertion. A missing
  hook needs an empty child for attachment. Only recognized child rows may
  be removed and repopulated for that operation. Existing DSM policy and
  Docker rows retain their order. A direct or unique delegated parent can
  be used. The operation is verified at the actual parent.
- The runner checks each affected table just before writing and reads it
  back after the change. Unknown rows, conflicting marks, failed reads or
  unexpected results halt the operation. Separate provider commands cannot
  exclude a concurrent writer. A failure may leave a partial change that
  requires fresh observation. Teardown reports failures, allows independent
  route cleanup and preserves unrecognized child contents. Standalone
  cleanup uses conservative recognition of the DSM package's rules.
- The worker records its PID, completed requests, failures and last exit
  status in a private runtime file. The [validator](../../../scripts/nas/validate-synology-runtime.sh)
  compares two samples 35 seconds apart. It requires independent identity,
  port and CGNAT expectations, a stable runtime and a successful completion
  without further failures. A structural pass leaves the
  [traffic matrix](MITIGATIONS.md#proving-packet-traversal) open.
- The [offline rollback check](HARDWARE.md#offline-rollback-comparison)
  compares private IPv4 and IPv6 exports and three network settings.
  Attest capture provenance and verify routes, interfaces, service,
  identity and companion state separately. No setting is restored by the tool.

## 5H-K re-review

The three findings were reproduced before correction. Two independent
reviewers cleared the corrected code within the offline scope. The tests
used simulated providers and did not contact the NAS.

1. **CONNMARK placement on retry.** A new PREROUTING delegation after a
   conditional TCP ACCEPT failed once and then passed on retry. The
   runner now records the requested position per family and hook before
   inserting a rule. A failed command or a lost readback retains that
   intent. Retries make no writes while the new delegate is misplaced,
   even if it is empty. Correcting its position or removing it permits
   recovery. Existing DSM policy is preserved. Teardown, including close
   when already off, still verifies ownership and the result of deletion.
   A new runner loses the in-memory record. Inspect placement before any
   restart and require the separate traffic check.
2. **Interrupted cleanup.** A deletion that took effect and returned 124
   left a private chain behind. The startup probe now checks the table
   after each deletion and verifies the exact remaining rule before
   proceeding. A timeout still fails startup. Unreadable state, external
   references or an unexpected rule stop further deletion. The 19 rule
   support and 16 NAT cases cover the lost replies and ambiguous states.
3. **Validator agreement.** A valid direct hook previously hid two
   unconditional DSM default jumps. Both implementations now reject
   that layout for INPUT, FORWARD and POSTROUTING in both families.
   Enabled IPv6 without filter previously failed even for expected
   NAT-only or unmanaged tables. Such profiles require a separately
   established complete table inventory and zero expected IPv6 UDP port
   in the [qualification procedure](HARDWARE.md#independent-runtime-inputs).
   The standard enabled profile continues to require filter and mangle.

## Local verification

The first four local commits after r3 are `3cc7fcefb` (revision),
`a4a3ff1d1` (workflow target), `a92190bb0` (worker health) and
`e6eb1a5d4` (DSM hooks). The [original experiments](MITIGATIONS.md)
used that fourth commit. Corrections follow as `05154c902` (startup),
`9cce087c0` (firewall provider) and `ee4d1f74e` (router integration).
The following checks passed on Docker-01, Linux amd64.

- The pinned upstream tag verified. All 20 downstream commits have trusted
  SSH signatures, one matching sign-off each, and a single-parent chain.
  `git range-diff` preserved the original 17 downstream commits. The patch inventory
  and checksums matched. Applying all 20 patches to a disposable checkout
  at the pinned upstream commit reproduced every intermediate Git tree
  in order and the exact final tree. A second replay from the retained series matched
  all 20 trees again. Both disposable checkouts were clean after replay.
- The pinned `./tool/go` reported Go 1.27.4. Nine packages passed
  `go test -mod=readonly -count=1` with the exclusions below. Focused
  checks in `util/linuxfw` and `wgengine/router/osrouter` also passed with
  `-tags ts_omit_iptables`. The pinned `gofmt` listed no changed Go files
  requiring formatting. Only temporary test executables were authorized.
- Eight isolated product shell suites passed. All 12 selected product shell files
  passed `bash -n` and ShellCheck 0.11.0 at style severity. The
  startup tests use disposable executable providers. No live firewall
  command was issued against DSM.
- The original nine individual losses now have router and executable
  provider regressions. Each isolated loss is repaired, and the subsequent
  healthy provider cycle performs no writes. Tests also cover failed port
  changes, partial writes, no progress, ambiguous ownership, independent
  IPv6 capabilities, interrupted startup probes and repeated removal.
- In the control checkout, 54 [runtime tests](../../../tests/quality/validate-synology-runtime.py)
  and 12 [rollback tests](../../../tests/quality/compare-synology-rollback.py)
  passed. A temporary Go test overlay reused the runtime fixtures to
  compare 37 synthetic layouts across Go and shell. Both accepted a
  structurally valid path with an earlier DSM policy drop. This was an
  expected limitation of structural checks. No traffic was generated.
- Control checks covered syntax, ShellCheck at error severity and shfmt
  for 28 shell files, plus 35 simulated release-branch scenarios. The
  control checkout has pending local changes. The accepted source object
  `0fad8b81a` exists locally, but no registered checkout is at that commit.
  Full control validation requires that checkout and `go run` for the
  text validator. Validation and the signed control commit are deferred.

The earlier full optional `ts_omit_iptables` run had two failures in
`TestPickFirewallModeFromInstalledRules`. Both `using-iptables-legacy` and
`no-firewall-iptables-only` expect iptables under a tag that omits it.
A focused rerun reproduced both assertions on the corrected source and
on the original signed `e6eb1a5d4` sources in a temporary test overlay.
The standard configuration passed.

The Go test run excluded every test calling `buildSPK`. Run all five
before relying on any package result.

- `TestDSM7StockBuildNumberDriftPreventsSPK`
- `TestDSM7SPKContainsRootControlManifest`
- `TestDSM7PackageModeTemplateMatchesActivePrivilege`
- `TestDSM7SPKFilenames`
- `TestUnsupportedDSMTargetsRejectBuild`

| Local verification input | SHA-256 |
| --- | --- |
| Candidate input | `a9d20ac9afddf79f86ffb401fa98afeb1ada2f4005eddfc5e6a38a90e2636ce5` |
| Patch order | `41f67181249c7195721fda6b2410efdbeebd9cce52600231fa4e4d43685a2c4b` |
| Patch checksum list | `567f3d4fd5db53ea144215cae4413ce6fdbc2e192588dedb21baf41722f653ee` |
| Runtime validator | `abef8e35fb6cbe4cb736dc4f9876efc9895e020df77c2f5b978a5ecc56dd77b7` |
| Runtime fixtures | `69cd0e12d0d3b29b66ea14d978b2e0bdffd97f1e3abf8019f53685852bf7c928` |
| Rollback comparison | `e6e67be0ab00a5e1be2836c5872e0e5b66d39333fa8d1b3337c4b079017b4a09` |
| Rollback fixtures | `04bb8cd4ef37cf0870349d4b845ed27d6f20e9d4b6fc9bc8792e2f34f2791f4e` |

The [ordered mail series](../../../patches/v1.106.7-r4/series) and its
[checksums](../../../patches/v1.106.7-r4/SHA256SUMS) describe the complete
stack. The validator and rollback hashes cover the local control files.
The original signed Git objects remain authoritative. A source-only
replay is separate from validation against the eventual sealed package
manifest.

## Remaining gates

Follow the [attended qualification plan](HARDWARE.md) only after the
[release procedure](../../runbooks/tailscale-synology-version-update.md)
has supplied build evidence and the applicable approvals. Keep the signed
r3 source and prior qualification records intact. Withdraw this local
candidate by leaving its work branch unpromoted. No production rollback
is required for these source changes.
