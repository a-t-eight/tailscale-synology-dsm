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

## Future owner decision

1. Obtain authorization for the exact repository, release ref, upstream base
   and reviewed head. Inspect the effective branch protection and all applicable
   GitHub rulesets, including inherited policies and configured check sources.
   Require a permitted writer with no applicable bypass for the change. If
   the current actor or applicable policy is uncertain, stop.
2. Start the release PR with the release ref at the exact pinned upstream
   commit and the head on the published, reviewed candidate work branch.
   Confirm both refs, the exact ordered signed commit stack, latest approvals
   for the current head, required review resolution and every applicable rule.
   Stop if the base is missing, ahead, behind or otherwise differs.
3. Record the current PR head, test merge result and mergeability. Require
   successful `synology-product` checks from the configured source for the exact
   work-branch push and associated PR run. Check the current test merge SHA and
   its result alongside the current PR head. GitHub evaluates a status it has on
   the test merge commit, and otherwise evaluates the head. Confirm all required
   checks, workflows and reviews at the revisions GitHub is evaluating. A check
   for a prior head, a different PR, or a workflow-dispatch run cannot satisfy
   this evidence requirement.
   [GitHub required status checks](https://docs.github.com/en/pull-requests/how-tos/merge-and-close-pull-requests/troubleshooting-required-status-checks)
4. Re-read the base, head, test merge result, checks and reviews immediately
   before a separately authorized, non-forced expected-old fast-forward to the
   exact reviewed head. Apply every active rule through the ordinary protected
   PR workflow. If GitHub rejects the update, an applicable rule cannot be
   satisfied, or the inputs move, stop and preserve the PR and signed commits
   for owner review. Cancel the attempt without rewriting the source history.
5. Read back the hosted release ref, commit signatures and exact terminal PR
   state. Record the rule suite for the actor, ref, old SHA and new SHA, with
   passing evaluations for every applicable rule source and no bypass. Preserve
   the PR, check and rule suite identifiers in the release evidence. If any
   result differs or is missing, stop before further release actions.
   [GitHub rule suite API](https://docs.github.com/en/rest/repos/rule-suites)

Historical [release PR #8](https://github.com/a-t-eight/tailscale-synology-dsm/pull/8)
recorded its reviewed head as the merge commit across 58 source commits. Consult
the live rules and exact current PR evidence for every new owner decision.
