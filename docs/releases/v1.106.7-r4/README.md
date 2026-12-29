# Tailscale Synology DSM v1.106.7-r4

**Unaccepted local candidate.** Two builds of the signed source produced
identical bytes for each role. Hosted verification, integration, DSM testing
and publication remain pending. The [candidate input](../../../release/candidates/v1.106.7-r4.yaml)
and [result](../../../tests/releases/v1.106.7-r4/release-identity.yaml)
leave the accepted release unchanged.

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
| DSM 7 sideload | `1.106.7-700106166` |
| Package Center reference | `1.106.7-720106166` |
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
  `go test -mod=readonly -count=1` including packaging fixtures. Focused
  checks in `util/linuxfw` and `wgengine/router/osrouter` also passed with
  `-tags ts_omit_iptables`. The pinned `gofmt` listed no changed Go files
  requiring formatting. The pinned Tailscale vet analyzer passed the
  Synology packaging, linuxfw and osrouter packages.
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
  historical checkout at `0fad8b81a` matched the accepted tree. The audit
  verified all 58 downstream signatures and sign-offs. The pinned control
  validators and offline repeat passed. Commits `defd364b9` and `780e149e8`
  record the recovery controls and the candidate source input.

The earlier full optional `ts_omit_iptables` run had two failures in
`TestPickFirewallModeFromInstalledRules`. Both `using-iptables-legacy` and
`no-firewall-iptables-only` expect iptables under a tag that omits it.
A focused rerun reproduced both assertions on the corrected source and
on the original signed `e6eb1a5d4` sources in a temporary test overlay.
The standard configuration passed.

All five previously deferred `buildSPK` cases passed in a focused run and
in the full standard suite.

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
The original signed Git objects remain authoritative. A restored incremental
bundle passed strict Git integrity checks, signature verification and tree
comparison when seeded from the pinned upstream commit.

## 5I local build evidence

Use the [source receipt](../../../tests/releases/v1.106.7-r4/source-validation/summary.json),
[build record](../../../tests/releases/v1.106.7-r4/reproducible-build/manifest.json)
and [asset ledger](../../../tests/releases/v1.106.7-r4/release-assets.tsv).
The SHA-256 of [the evidence checksum file](../../../tests/releases/v1.106.7-r4/SHA256SUMS)
is `94b00f8b944c70803f52358c93bd1178bd357fb2721c61e66aa6032c8af8b230`.

On Docker-01 the retained directory is
`tailscale-synology-dsm-v1.106.7-r4-artifacts-ee4d1f74e` beside the source
checkout. Each SPK is 42,086,400 bytes. Verify the filename, directory,
role and full checksum before any subsequent transfer.

| Relative path | SHA-256 |
| --- | --- |
| `sideload/tailscale-x86_64-1.106.7-700106166-dsm7.spk` | `880b7e02325c97b255e7c54bb242e5f888bc37268eab5465fae2b59109229d9f` |
| `package-center-reference/tailscale-x86_64-1.106.7-720106166-dsm7-2.spk` | `c725d6418936e97af21f31c37872817027e00aed7316ad74f627f348f7af9b3e` |

Both offline builds used the same Linux amd64 host, Go 1.27.4, verified
module cache and Git committer epoch `1798526653`. The first build used
the source helper and existing compilation cache. The second used the
candidate wrapper with a fresh compilation cache. The complete SPKs matched
within each role. The shared inner archive has SHA-256
`67b7910278fdbfd02064e64bde19078d348ed3fdc7649d8039cb0913e25ec882`.
The binaries report `1.106.7-20-tee4d1f74e` and the exact clean r4 revision.

Each archive passed the static inspector and an
[independent comparison](../../../tests/releases/v1.106.7-r4/reproducible-build/static-package-review.json)
against the signed templates. The two roles differ in INFO, the active
and package privilege files and the root payload manifest. The sideload
starts with package-account privileges. The reference grants additional
daemon capabilities. Only the sideload is eligible for attended trials.
The [comparison with r3](../../../tests/releases/v1.106.7-r4/reproducible-build/previous-package-comparison.json)
found changes in the two binaries, startup and reconciler scripts and
corresponding metadata. File ownership and modes remained stable.

The [packaged CLI check](../../../tests/releases/v1.106.7-r4/reproducible-build/package-action.json)
used a mock Unix socket for each role. Each CLI sent the expected
reconciliation request and received HTTP 200. Live daemon behavior,
firewall traversal and recovery remain separate hardware checks.

For shell regressions, set `LC_ALL=C`, `TZ=UTC` and `TMPDIR=/tmp`.
The initial `en_US.UTF-8` fixture sorted manifest paths differently from
the verifier. A direct comparison reproduced the ordering difference.
All 36 bootstrap fixture cases and all eight suites passed under the
package's byte ordering. Check the locale in hosted runs.

## Remaining gates

Follow the [attended qualification plan](HARDWARE.md) only after the
[release procedure](../../runbooks/tailscale-synology-version-update.md)
has completed hosted validation and the owner has approved integration
and the applicable hardware stage. Keep the signed
r3 source and prior qualification records intact. Withdraw this local
candidate by leaving its work branch unpromoted. No production rollback
is required for these source changes.
