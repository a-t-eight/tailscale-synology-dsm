# Tailscale Synology DSM version update

## Purpose

This runbook adapts the downstream Synology patch stack to one explicitly
selected Tailscale release. Start from an explicit candidate input under
`release/candidates/`. Use `release/manifest.yaml` to identify the accepted
baseline. Promote the candidate only after acceptance closeout.

## Safety boundary

Automation may inspect, adapt, test and build candidate artefacts. It must not:

- install or upgrade the production package;
- run root bootstrap on DSM;
- alter production firewall or netfilter state;
- reboot DSM;
- publish a stable release;
- approve its own pull request.

## Phase 1 — select and pin

1. Record the task in a durable release issue, pull request or release record.
2. Identify the explicit upstream tag, annotated tag object and peeled
   commit from the declared upstream repository. Verify the exact supported
   identity with the offline verifier and its pinned evidence.
3. Record the verified upstream identity, accepted baseline, downstream
   revision, package identities, branches, patch and evidence paths, and Go
   package list in the candidate input. The current example is
   [v1.106.7-r2](../../release/candidates/v1.106.7-r2.yaml). A later revision
   also pins its preceding candidate commit and tree in `source_base`.
   [Upstream and numbering policy](../governance/upstream-and-release-policy.md)
4. Review the input before creating a source worktree. Preserve
   `release/manifest.yaml` and all closed records during preparation.

## Phase 2 — audit the accepted baseline

Run from the control worktree with the accepted source checked out separately.

```bash
bash scripts/release/audit-inputs.sh --source-repo "$accepted_source"
```

## Phase 3 — prepare the adaptation worktree

Set `source_repo`, `candidate_input` and `worktree` to the existing source
repository, reviewed candidate input and a new absolute sibling worktree path.
Run on the designated Linux build host. Measure checkout and cache space and
retain a 5 GiB free-space reserve.

```bash
bash scripts/release/prepare-version.sh \
  --source-repo "$source_repo" \
  --candidate-manifest "$candidate_input" \
  --target-worktree "$worktree" \
  --plan-only
```

Repeat with `--confirm-create` after checking the exact printed identities.
The worktree starts at the pinned source commit and receives the staged
source hook and signing configuration. For a later revision, pass the clean
preceding candidate as `source_repo`. Preparation verifies its sealed source
identity and signatures before creating the new worktree. For an initial
revision, the start commit is the verified upstream commit. If the worktree was created separately,
run `scripts/setup-worktree.sh --role work` with its exact paths and
`--candidate-manifest` before committing.

## Phase 4 — adapt the signed source stack

1. Review the previous changes before adapting them. Record any omitted
   historical changes and their rationale. The r3 delta and evidence are
   retained in the [historical record](../releases/v1.98.96-r3/README.md).
2. Resolve conflicts in source, preserving logical changes in separate signed
   and signed-off commits. Run the focused product shell and Go tests using
   the source worktree and `./tool/go`.
3. Review `git range-diff` between the accepted downstream range and the
   candidate range.
4. Export the signed source commits in order with `git format-patch` from the
   pinned upstream commit through the exact candidate tip. Retain the patch
   filenames in `series` and digest each file in `SHA256SUMS` in that order.
   Regenerate the export after any source correction.
5. Retain access to the signature-bearing commit objects. Mail patches omit
   the Git commit signatures. The candidate validator checks original commits
   individually against the pinned signer trust and replays patches in a
   disposable checkout with hooks and signing disabled.

## Phase 5 — intake and inspect the first build

Use the source revision's `tool/build-synology-root-bootstrap.sh` from the clean
candidate worktree. Pass a new absolute output directory outside all
worktrees. Use the repository-pinned Go toolchain and the source helper's
version and timestamp policy. The resulting sideload and Package Center
reference each need their own filename, full package version and SHA-256.

Record the exact source commit and tree, signed patch order, package identities
and checksums in `tests/releases/<candidate>/release-identity.yaml`. Set
`status` to `unaccepted` and verify each artifact with
`scripts/release/inspect-spk.sh --manifest "$candidate_result" --spk "$spk"`
using its explicit `--artifact-role`. Capture checksums from the first build
for independent comparison. The stock upstream and downstream display versions
can match. Use the full package filename, reviewed SHA-256, source commit and
binary identity to distinguish builds.

## Phase 6 — validate source and reproduce candidates

Use the full candidate identity manifest as `candidate_result`, with the
source at its recorded commit and tree.

```bash
bash scripts/release/validate-release.sh \
  --source-worktree "$worktree" \
  --manifest "$candidate_result" \
  --role candidate \
  --round-trip

bash scripts/release/build-candidate.sh \
  --source-worktree "$worktree" \
  --manifest "$candidate_result" \
  --role candidate \
  --output-root "$rebuild_output" \
  --dry-run
```

Replace `--dry-run` with `--confirm-build` for the independent build. Use a new
absolute `rebuild_output` outside all worktrees. The wrapper verifies the exact
signed source and patch tree, checks both output roles against the captured
identities, and records build metadata and checksums.

## Phase 7 — reproducibility and package inspection

1. Build the same source in the same pinned environment independently.
2. Compare the complete SPK bytes.
3. Inspect outer SPK metadata.
4. Inspect the inner package payload.
5. Verify architecture, DSM floor, version and service scripts.
6. Classify every differing package variant.
7. Reject unexplained differences.

## Phase 8 — manual DSM acceptance

On the designated test hardware, validate:

- installation or upgrade;
- binary and source identity;
- retained state and node identity;
- routing preferences;
- LocalAPI access;
- TUN and netfilter state;
- service lifecycle;
- reboot behaviour when required;
- rollback viability.

A successful build is not DSM acceptance.

## Phase 9 — collect reviewed evidence

Keep the full source and build receipts, the two package hashes, and the
reviewed `release-identity.yaml` under the candidate evidence path. Seal the
sanitised files with a candidate `SHA256SUMS`. Use a fresh staging directory
when collecting from a reproduction run. Review any DSM evidence before
including it in the candidate record.

## Phase 10 — close out, publish, and record publication

First complete the acceptance closeout on `synology/main` using:

```text
docs/runbooks/tailscale-synology-release-closeout.md
```

The closeout record freezes the accepted source, package, evidence, hardware
validation, limitations, and future-change rule. It may be completed before a
public GitHub release exists.

Stable publication remains a separate explicit human action after:

- source validation;
- package validation;
- reproducibility;
- DSM hardware acceptance;
- evidence review;
- rollback review;
- acceptance closeout review and integration.

After publication, create a separate publication record at:

```text
docs/releases/<package-release>/PUBLICATION.md
```

Record the signed tag and object, publication timestamp, exact public asset
identities and checksums, reachability checks, and any publication-control
limitations. Do not rewrite the frozen acceptance closeout to make it read as
if publication had already occurred.

Future functional changes require a new downstream revision or a newer pinned
upstream release.
