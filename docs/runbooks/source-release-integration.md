# Rehearse signed source release integration

Use this runbook for a multi-commit Synology source candidate. Its source
identity comes from the candidate result in `tests/releases/`. A successful
rehearsal provides local evidence for a future owner decision.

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

## Owner-authorized source release integration

Use this procedure for a separately authorized hosted operation on a
`release/*-synology` branch. The rehearsal command above operates only on
temporary local refs.

1. Verify the effective rules and the owner's authority for the exact ref. The designated
   sole owner is `a-t-eight` (GitHub user ID `169643290`). Confirm that the
   owner is listed as `User` with bypass mode `always` for workflow ruleset
   `21299880`, covering the PR and `synology-product` check. Verify that
   ruleset `21244761` requires verified signatures and linear history, blocks
   deletion and non-fast-forward updates, and has an empty bypass list.
   Check any other applicable protection, including a closed-branch freeze.
   Stop if the effective rules or intended actor differ.
2. Establish the release PR from the correct base. Before creating the release
   branch, verify that the reviewed work branch is already hosted at the
   exact signed candidate tip and that its history reaches the pinned upstream
   commit. GitHub checks newly reachable commits for signatures when a ruleset
   applies to branch creation. For v1.106.7, the upstream base
   `d2641f8fb86254fe12d145ff57e6846603ef0257` is unsigned and is outside the
   history of the upstream mirror `main`. Verify its reachability through the
   hosted work branch before seeding the release ref. Seed the release ref at
   the pinned upstream commit, or verify that an existing target is exactly at
   that base. Open the source PR from the exact work tip to that release ref.
   The approved offline tag verification establishes the pinned upstream
   provenance. Verify the downstream commit signatures separately.
   [Upstream tag evidence](../../release/upstream/v1.106.7/README.md)
   · [GitHub signature rules at branch creation](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets#require-signed-commits)
3. Obtain the owner's recorded review of that PR. The configured minimum is
   zero GitHub approving reviews. The owner records a personal authorization
   tied to the PR, exact base, reviewed head and tree, ordered signed commits,
   sealed evidence checksum, and exact required check results. Resolve review
   threads and any requests for changes. GitHub authors cannot approve their
   own PRs. Keep the owner's record separate from GitHub approving reviews.
   [GitHub approving reviews](https://docs.github.com/en/pull-requests/how-tos/review-pull-requests/approving-a-pull-request-with-required-reviews)
4. Verify successful `synology-product` checks from the configured source for
   the exact work-branch push and associated PR run. Record the PR head,
   mergeability and current test merge SHA. GitHub evaluates a status on the
   test merge commit when present and otherwise evaluates the head. Verify all
   required checks at the revisions GitHub evaluates. Failed, missing, stale
   or misattributed results block promotion, including results supplied only by
   a workflow dispatch.
   [GitHub required status checks](https://docs.github.com/en/pull-requests/how-tos/merge-and-close-pull-requests/troubleshooting-required-status-checks)
5. Re-read the base, head, applicable rules, current test merge, checks and
   review disposition immediately before the owner's separately authorized,
   non-forced expected-old fast-forward. Preserve the exact reviewed signed
   tip, including every commit ID. If using the workflow exception, the owner
   records its scope and reason for this update under ruleset `21299880`.
   Passing validation remains a release requirement and the mandatory
   ruleset continues to apply.
   Automation may prepare evidence and rehearse the operation. The owner makes
   the decision and performs any authorized live exception. Stop if a check
   fails or disappears, the inputs move, or GitHub rejects the update.
6. Read back the exact release ref, signatures and terminal PR state. Archive
   the rule suite for the actor, ref, old SHA and new SHA with the PR and
   check-run IDs. Require passing evaluations for the mandatory ruleset and
   any other mandatory protections. Record the ordinary pass or the documented
   owner bypass of workflow ruleset `21299880` only. Missing, mismatched or
   bypassed mandatory results block further release actions.
   [GitHub rule suite API](https://docs.github.com/en/rest/repos/rule-suites)

Historical [release PR #8](https://github.com/a-t-eight/tailscale-synology-dsm/pull/8)
recorded its reviewed head as the merge commit across 58 source commits. Consult
the live rules and exact current PR evidence for every new owner decision.
