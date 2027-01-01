# v1.106.7-r7 stopped-process verification

Both x86_64 packages reproduced on Docker-01. DSM acceptance is pending.
The [candidate input](../../../release/candidates/v1.106.7-r7.yaml) pins
the signed r6 tip `5d7ffb45c9d2de89d19eb1e3d65bfed586802278` and tree
`9ffdff5e32381fd07513e67bf17ffa9e7195c2bf`. The r7 DSM 7 sideload and
Package Center reference numbers are `700106169` and `720106169`.

## Failure and evidence

On r6, DSM reported an incomplete stop check even though repeated firewall
and route comparisons matched the clean baseline. Both direct daemon checks
passed. The package verifier subsequently stopped at the process guard
twice on the same unrelated process. It exposed a nonempty title with no
final NUL. The original shutdown log does not identify a PID.

The [Synology 7.4-90080 GPL sources](https://archive.synology.com/download/ToolChain/Synology%20NAS%20GPL%20Source/7.4-90080)
for Gemini Lake explain how this can happen.

- [OpenSSH](https://global.synologydownload.com/download/ToolChain/Synology%20NAS%20GPL%20Source/7.4-90080/geminilake/openssh.txz)
  selects `SPT_REUSEARGV` for Linux in `configure.ac` lines 794–806.
  `session.c` line 2915 sets the session title. The compatibility
  implementation writes it over the original argument storage in
  `openbsd-compat/setproctitle.c` lines 159–164.
- [Linux 4.4.x](https://global.synologydownload.com/download/ToolChain/Synology%20NAS%20GPL%20Source/7.4-90080/geminilake/linux-4.4.x.txz)
  handles rewritten titles in `fs/proc/base.c` lines 292–385.
  When it finds a NUL it copies exactly the length before the delimiter.
  The [Linux manual](https://man7.org/linux/man-pages/man5/proc_pid_cmdline.5.html)
  explains why programs can change the layout. These public sources do
  not establish the exact DSM binaries installed on a particular device.

| Archive | SHA-256 observed during source review |
| --- | --- |
| openssh.txz | `e36222d96adcbee52f1a7fa4b1ddd1bf49d69cd6105f995bf54b9570eee42a06` |
| linux-4.4.x.txz | `b95d1e340b6f135fbbde7044cc93b84b1cd6e55b648954d1c3007cfd97a5cddc` |

## Guard behavior

[Bash read](https://github.com/gnu-mirror-unofficial/bash/blob/master/builtins/read.def#L706-L747)
returns failure at EOF while assigning the residual bytes. A hard read
error can return before assignment. Treat a nonempty final field as a
single argument and check it against the same exact package paths as any
terminated field. This also catches a final reconciler path after a normal
interpreter argument. The pattern is consistent with the
[Bash community FAQ](https://mywiki.wooledge.org/BashFAQ/001) and
[Prometheus procfs](https://github.com/prometheus/procfs/blob/master/proc.go#L120-L132).

An unrelated process needs no name-based exception. Keep blocking on a
live process with missing, unreadable or empty argument data. Preserve
the existing checks for a running daemon, process exit, zombies and kernel
threads. Process titles alone never authorize a signal or cleanup.

## Local verification

The initial r6 fixture run reproduced four failures before the guard
changed. All ten mocked Synology shell suites passed on r7, including
47 of 47 root bootstrap cases. In the independent 27-case comparison
r6 failed eight cases and r7 passed all 27. That comparison used
synthetic process files and a mock verifier on Docker-01 with Bash 5.3.9.
It exercised the precheck and postcheck, exact
package paths, unrelated titles, unreadable inputs, kernel threads and
zombies. Four additional probes covered a hard read error after a valid
field, a path containing a space, an embedded newline and an empty middle
argument.

The product shell checks used the script list from
`.github/workflows/synology-product.yml`. All 15 scripts passed
`bash -n` and ShellCheck 0.11.0 at style severity. The preupgrade script
also passed `sh -n`. `git diff --check` passed. The packaged revision
constant, both sets of Go expectations and the wrapper literals were checked against the new input
and the numbering formula.

- Candidate input SHA-256 `7ede948ffdadba6d2cde9ca206cd8a1a9d9c469b6437368ff8cd187855dcfd03`
- Bootstrap SHA-256 `c3af9392eaf58aa5f965cb0195bb41c3098326268c9336a60cfd4bbcea577944`
- Root bootstrap test SHA-256 `8dae557d0bf4b011402d7c9474eb177b1093f4d02e045080b29f455fc6e3a0e4`

## Signed source and patch replay

The local branch `work/v1.106.7-r7-synology` adds three commits to r6.

| Change | Signed Git commit |
| --- | --- |
| Package identity and expected filenames | `1445c7d66a0334a6462bf9644bf4b069091d9d79` |
| Stopped-process guard and regression tests | `10c5d62bf696699a31dbe6f19916abc7280f9d03` |
| Enable the r7 product push check | `b6af5b26862ba3836a4a5466b305a25b6eec8001` |

The source tree is `e921aa487355a3cdf485d3894ba402437ce001c7`.
The third commit changes only the push filter in
`.github/workflows/synology-product.yml` from r6 to r7. The scoped
offline verifier matched the annotated `v1.106.7` tag and its SSH
signature. The patch base is `d2641f8fb86254fe12d145ff57e6846603ef0257`.

The [series](../../../patches/v1.106.7-r7/series) lists 39 mails.
From the source worktree, use an empty destination and the base and tip
above to reproduce them.

```bash
LC_ALL=C git format-patch --full-index --binary --no-signature \
  --output-directory "$target" "$upstream..$tip"
```

The export regenerated byte for byte. `git range-diff` against the initial r7 tip showed
38 unchanged commits and the trigger correction. Only the total in each
subject changed in the earlier 38 mails. Two independent replays reproduced
every intermediate tree. The strict index replay checked whitespace
and used no three-way fallback. The repository's isolated `git am --3way`
replay also matched the authors, author timestamps, subjects and
sign-offs. The release wrapper replayed the complete series against the
new candidate result.

Mail patches omit Git signatures. The retained bundle requires the
pinned upstream commit. Restoring it into a repository populated only
with that upstream history verified the complete parent chain, all 39
owner signatures and exactly one matching author sign-off per commit.
The restore had no remote or shared object database.

| File | SHA-256 |
| --- | --- |
| series | `cc35858a028f12788e1df53fd2fa760a76f745461f9ab924ebc29ed15bd058a2` |
| [SHA256SUMS](../../../patches/v1.106.7-r7/SHA256SUMS) | `5e83108d5ad038b785891be2c39a110e2ca8b559a5a71b905b29ff8d311de46e` |
| tailscale-synology-v1.106.7-r7-b6af5b268-signed-source.bundle | `5dff5b58230b9e92be265f8189acd53ec230320b4438760092257555106e1063` |

The bundle and its checksum are outside Git in the Docker-01 sibling
directory `tailscale-synology-dsm-v1.106.7-r7-source-b6af5b268/`.

## Focused Go verification

Pinned Go 1.27.4 on Linux amd64 passed 68 top-level tests and 474
subtests across nine packages at the initial r7 tip `10c5d62bf`. There were no
failures or skips among the selected tests. Module verification, pinned
`gofmt` on the three changed Go files and `./tool/go vet -p=2` on all
eight package patterns passed. The source worktree remained clean.

The filters omit both tests that create synthetic SPKs, privileged or
host-routing fixtures and non-loopback socket tests. This run covers
package numbering, INFO fields, expected filenames, CLI behavior and
mocked netfilter and routing paths. It does not qualify built packages
or hardware.

<details>
<summary>Focused test selection for an offline Docker-01 checkout</summary>

Use the signed source worktree with its cached, pinned toolchain and
module cache. Run the groups separately and check each exit status.

```bash
export GOMAXPROCS=4 GOENV=off GOWORK=off GOFLAGS=-mod=readonly
export GOTOOLCHAIN=local GOPROXY=off GOVCS='*:off' GOSUMDB=off
export TS_USE_GOCROSS=0 TS_GO_NEXT=0
./tool/go test -count=1 -json -p=2 -parallel=4 -timeout=4m \
  -run '^Test(BuildTimestamp(UsesCurrentTimeWhenSourceDateEpochUnset|UsesSourceDateEpoch|RejectsInvalidSourceDateEpoch)|Synology(PackageRevision|Targets)|DSM6StockBuildNumber|DSM7(RevisionSlots|BuildNumberBoundaries|BuildNumberRejectsUnsupportedInputs|StockBuildNumberDriftPreventsSPK|InnerStaticEntriesIncludeBootstrap|BootstrapIntegrationMetadata|Info|SPKFilenames|PKGDeps)|RootPayloadManifest(IsCompleteAndDeterministic|RejectsUnsafeInnerMembers)|UnsupportedDSMTargetsRejectBuild)$' \
  ./release/dist ./release/dist/synology
./tool/go test -count=1 -json -p=2 -parallel=4 -timeout=4m \
  -run '^Test(ShortUsage|UpdateMaskedPrefsFromUpFlag|CheckForAccidentalSettingReverts|PrefsFromUpArgs|UpdatePrefs|ParseNLArgs|NoDups|FlagAppliesToOS|SynologyNetfilterStop(Command|VerifierBuildAvailability|CommandPreservesCLIArguments))$' \
  ./cmd/tailscale/cli ./cmd/tailscaled
./tool/go test -count=1 -json -p=2 -parallel=4 -timeout=4m \
  -run '^Test((Serve)?DebugReconcileSynologyNetfilter|Synology.*|ConsolidateRoutes|ConfigEqual|RouterStates|ReconcileSynologyNetfilterInactiveRouter|IPRulesForUBNT|SetSkipsNetfilterAddonsWhenSetupFails|SetRemovesOrphanWithNetfilter|CleanUpRemovesV6OrphanWithoutNetfilter)$' \
  ./ipn/ipnlocal ./ipn/localapi ./util/linuxfw ./wgengine/router/...
```

</details>

## Local candidate builds

The [unaccepted result](../../../tests/releases/v1.106.7-r7/release-identity.yaml)
pins signed commit `b6af5b26862ba3836a4a5466b305a25b6eec8001` and tree
`e921aa487355a3cdf485d3894ba402437ce001c7`. Both builds used the same Docker-01
host, pinned Go 1.27.4, verified module cache and source timestamp
`1798833948`. The [second build](../../../tests/releases/v1.106.7-r7/reproducible-build/manifest.json)
started with an empty Go compilation cache. Each complete SPK matched
its first build byte for byte. The new Git revision changes both binaries.
The package numbers are unchanged. Use only the hashes below for this tip.

| Package | DSM version | SHA-256 |
| --- | --- | --- |
| Sideload | `1.106.7-700106169` | `f25d427fe85b47b17c8593f35a40ab85608b4cd65e6d81d966a8c87b4db33220` |
| Package Center reference | `1.106.7-720106169` | `3ab928d9874851fe59977840056e66fdf1f5cb1e6c9ebe7f1250ee924333d012` |

The two roles share an identical inner payload and retain distinct DSM
privileges. Both packaged CLIs reported `1.106.7-39-tb6af5b268` and
passed the isolated mock LocalAPI check. The bootstrap guard from each
SPK passed nine cases against synthetic process data. Neither test
starts the DSM service.

The [validation summary](../../../tests/releases/v1.106.7-r7/source-validation/summary.json)
covers all nine Go packages with 520 passing tests and 2089 passing
subtests. It lists 16 skipped tests and 3 skipped subtests. All 10
shell suites and 119 offline control tests passed.

The earlier candidate at `10c5d62bf` stopped before packaging on its first
rebuild attempt when
`TestConfigureExitNode/auto-any-via-policy` returned an empty hostinfo
exit-node ID. The case passed in 20 consecutive runs, a full
`ipnlocal` run and the repeated release validation. The original cause
remains unconfirmed. No tests or product files changed between runs.

The [evidence index](../../../tests/releases/v1.106.7-r7/SHA256SUMS) has SHA-256
`20f7398c8986dc53aaa1b24955ac54a22cffb0f00a9887fdc4f6d922721b42da`. One copy of each SPK remains on
Docker-01 under `tailscale-synology-dsm-v1.106.7-r7-artifacts-b6af5b268/`.

## Remaining gate

Keep the installed r6 stopped. Its approved payload still runs the old
guard during removal. A local r7 source change cannot clear that check.
The upgrade needs a separately reviewed r6 removal path. Keep the
companion at 1.1.0-4. No manual approval-file or firewall changes are
part of this correction.
