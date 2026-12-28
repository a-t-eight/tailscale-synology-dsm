# Signed source release integration

Use this runbook for a multi-commit Synology source candidate. Its source
identity comes from the sealed candidate result in `tests/releases/`. Start
with local rehearsal. Creating the protected upstream base and promoting the
reviewed signed source each require owner authorization.

## Docker-01 rehearsal

Use a clean control checkout containing the candidate input, exported mail
patches and sealed evidence. Use the clean source checkout on the candidate's
`work/*-synology` branch. From the reviewed release record, take the full
upstream commit, full signed source tip and SHA-256 of the evidence
`SHA256SUMS` file. Pass those reviewed values explicitly.

```bash
bash scripts/governance/rehearse-source-integration.sh \
  --source-worktree /path/to/candidate-source \
  --manifest tests/releases/RELEASE_ID/release-identity.yaml \
  --expected-base UPSTREAM_COMMIT_SHA \
  --expected-head REVIEWED_SOURCE_SHA \
  --expected-evidence-sha256 REVIEWED_SHA256SUMS_SHA256
```

The command checks that the evidence checksum covers the candidate result and
the entire evidence directory. The release validator checks the candidate input,
upstream annotated tag pin, exact source tree, trusted signatures, one matching
sign-off per commit and ordered patch replay. The rehearsal imports the reviewed
tip's Git objects into a disposable bare repository with no remotes. It requires
each commit to have exactly one parent, starting at the pinned upstream. It
creates the candidate's `release/*-synology` ref there at upstream, moves it
with an exact expected-old comparison, rejects a stale retry and verifies the
original signed commits after reading the ref back.

The command uses the configured scratch location (`TMPDIR` or `/tmp`) and
removes its temporary repositories on exit. `--fast` in the canonical validation
invocation covers shell and patch validation. Use the candidate's sealed evidence
for the separately run Go and package checks. Every run is local.

Run the regression checks against a recorded multi-commit candidate with an
available source worktree. They prepare independent local fixtures and exercise
failed identity, evidence, trust, branch, cleanliness, order and signature
checks as well as the exact successful update and its stale retry.

```bash
bash tests/governance/rehearse-source-integration.sh \
  /path/to/candidate-source tests/releases/RELEASE_ID/release-identity.yaml
```

Run the offline branch preparation and restoration regression by itself with
`bash tests/governance/prepare-release-branch.sh`. The routine repository
validator also runs it.

## Prepare the protected release base

The designated sole owner is `a-t-eight` (GitHub user ID `169643290`). Run
the helper on a host with `gh` authenticated as that owner and both the clean
control checkout and clean signed source worktree. Take the full upstream
commit, signed source tip and evidence SHA-256 from the reviewed candidate.
With owner approval, publish the exact signed tip to its manifest-defined
work ref.
GitHub must be able to reach the pinned upstream through the work branch.
The supported offline tag verification establishes upstream provenance.
Each downstream signature and sign-off is checked separately.
[Upstream tag evidence](../../release/upstream/v1.106.7/README.md)
· [GitHub signature rules at branch creation](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets#require-signed-commits)

For an absent release ref, run the default dry run first. Without
`--confirm-create`, the helper reruns the local rehearsal and reads hosted state.
Keep the JSONL receipts outside the clean checkouts and capture diagnostics
from standard error separately.

```bash
bash scripts/governance/prepare-release-branch.sh \
  --source-worktree /path/to/candidate-source \
  --manifest tests/releases/RELEASE_ID/release-identity.yaml \
  --expected-base UPSTREAM_COMMIT_SHA \
  --expected-head REVIEWED_SOURCE_SHA \
  --expected-evidence-sha256 REVIEWED_SHA256SUMS_SHA256 \
  > /path/to/preflight-receipts.jsonl
```

The helper rejects any existing release ref, including one at the exact
pinned base. If the release ref is already seeded, leave it in place.
Independently verify its exact ref and base SHA, the exact signed work tip,
the full effective protections and the attributable creation suite before
opening the draft PR. Verify any temporary lock was removed after restoration.
Stop if any evidence is missing or differs from the reviewed candidate and
policy.

1. Review the exact fork, target ref, signed work tip, expected base and rules.
   Workflow ruleset `21299880` requires a pull request and `synology-product`
   and grants the designated owner its named `User` bypass. Integrity
   ruleset `21244761` requires verified signatures and linear history and
   blocks deletion and non-fast-forward changes with an empty bypass list.
   Stop on a changed identity, a conflicting target, unexpected effective
   rules, or other protection such as a closed-branch freeze.
2. For an absent ref, the owner can authorize ordinary creation at the
   exact base. Repeat with `--confirm-create` and retain a fresh receipt.
   During either live creation path, avoid concurrent changes to the refs
   and rulesets. The final GitHub reads and creation are separate requests.
   On failure, check whether the ref exists and read the rule suite for the
   owner, exact ref, all-zero old SHA and pinned new SHA. Stop if the only
   attributable failure cannot be confirmed as inherited upstream linear
   history.
3. For that sole failure, verify the pinned upstream history accounts for the
   merge commits and the downstream range adds none. Obtain separate owner
   approval for the exact full ref and base SHA. Repeat with both
   `--confirm-create` and
   `--approve-linear-history-exception refs/heads/release/RELEASE_ID-synology UPSTREAM_COMMIT_SHA`,
   using the full manifest-defined ref. This retry always makes a fresh
   ordinary creation attempt. It applies the exception only after a new,
   attributable rejection with linear history as the sole failure. Keep a
   fresh receipt for this attempt.
4. On the exception path, the helper records the live rules, creates and
   verifies a temporary exact-ref ruleset that blocks updates, deletion and
   non-fast-forward changes and requires signatures. It then applies the
   exact-ref exclusion to `21244761`. It creates the ref at the approved upstream SHA while
   the temporary lock is active. It restores the original `21244761`
   conditions, verifies the permanent rules and `21299880`, and removes
   only the verified temporary lock after restoration. Review the receipt
   against live readback and confirm the target, actor, before SHA, after
   SHA and passed creation suite. The authorization is consumed by this
   exact seed operation.
5. Once preparation and policy readback are verified, open the source PR as
   a draft from the exact work tip to the release ref at upstream. Leave
   auto-merge disabled and retain the exact hosted check and policy receipts.
   [v1.106.7-r2 hosted example](../releases/v1.106.7-r2/HOSTED-VERIFICATION.md)

### Recovery after an interrupted creation

Any failed or uncertain protection restoration blocks further release work.
Keep the temporary lock in place and retain the receipts. The `policy-before`
event has the original integrity conditions and workflow snapshot.
`lock-planned` identifies the temporary ruleset by name and scope, and
`lock-created` records its ID when available. Consult `recovery-required`
if emitted. Use those identities to check the live lock, exact target ref
and rule suite before retrying any operation.

The owner restores the exact recorded conditions on `21244761` while the lock
remains active. Independently read back the original conditions, active
enforcement, empty bypass list and all four effective integrity rules for the
exact branch. Compare `21299880` with the workflow snapshot. Resolve any
uncertainty about the target state or creation suite while the lock is in
place. Once the live reads agree with the receipts, remove only the verified
temporary ruleset and re-read both permanent rulesets, the target branch
protections and the temporary ruleset's absence. Retain the restoration,
cleanup, exact ref readback and creation suite evidence. An unresolved read
or conflicting state keeps the operation blocked.

## Promote the exact signed source

1. Obtain the owner's recorded review of the hosted source PR. The configured
   minimum is zero GitHub approving reviews. The owner records a personal authorization
   tied to the PR, exact base, reviewed head and tree, ordered signed commits,
   sealed evidence checksum, and exact required check results. Resolve review
   threads and any requests for changes. GitHub authors cannot approve their
   own PRs. Keep the owner's record separate from GitHub approving reviews.
   [GitHub approving reviews](https://docs.github.com/en/pull-requests/how-tos/review-pull-requests/approving-a-pull-request-with-required-reviews)
2. Verify successful `synology-product` checks from the configured source
   for the exact work-branch push and associated PR run. Record the workflow
   run and job IDs, the reported check SHA, app identity, PR head, mergeability,
   and current test merge SHA and tree. GitHub evaluates a status on the test
   merge commit when one exists there for the required context. Otherwise,
   verify the head checks. Verify the exact source tested by the workflow.
   Failed, missing, stale or misattributed results block promotion, including
   results supplied only by a workflow dispatch.
   [GitHub required status checks](https://docs.github.com/en/pull-requests/how-tos/merge-and-close-pull-requests/troubleshooting-required-status-checks)
3. Re-read the base, head, applicable rules, current test merge, checks and
   review disposition immediately before the owner's separately authorized,
   non-forced expected-old fast-forward. Preserve the exact reviewed signed
   tip, including every commit ID. If using the workflow exception, the owner
   records its scope and reason for this update under ruleset `21299880`.
   Passing validation remains a release requirement and the mandatory
   ruleset continues to apply.
   Automation may prepare evidence and rehearse the operation. The owner makes
   the decision and performs any authorized live exception. Stop if a check
   fails or disappears, the inputs move, or GitHub rejects the update.
4. Read back the exact release ref, signatures and terminal PR state. Archive
   the rule suite for the actor, ref, old SHA and new SHA with the PR and
   check-run IDs. Require passing evaluations for the mandatory ruleset and
   any other mandatory protections. Record the ordinary pass or the documented
   owner bypass of workflow ruleset `21299880` only. Missing, mismatched or
   bypassed mandatory results block further release actions.
   [GitHub rule suite API](https://docs.github.com/en/rest/repos/rule-suites)

Historical [release PR #8](https://github.com/a-t-eight/tailscale-synology-dsm/pull/8)
recorded its reviewed head as the merge commit across 58 source commits. Consult
the live rules and exact current PR evidence for every new owner decision.
