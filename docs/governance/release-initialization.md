# Release branch initialization

**Proposed policy.** Until a separately approved migration, the
[current rulesets](automation.md#branch-protection-and-merge-policy) and
[source integration runbook](../runbooks/source-release-integration.md)
remain in force. This design covers seeding an absent ref at the pinned
upstream commit. Integration and publication retain separate approvals.

## Why separate creation from updates

For [r5](https://github.com/a-t-eight/tailscale-synology-dsm/pull/19),
[GitHub rejected creation](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/rulesets/rule-suites/6188736759)
at upstream solely on linear history. All 28 merges predated the 25
single-parent downstream commits. The [authorized retry](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/rulesets/rule-suites/6188908222)
used the temporary lock and an exact exclusion, then restored the original
policy. That operation did not exercise this design.

GitHub documents a reachability exception for [signed commits on creation](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets#require-signed-commits).
The [REST schema](https://docs.github.com/en/rest/repos/rules#create-a-repository-ruleset)
offers `do_not_enforce_on_create` for checks and workflows only.
`required_linear_history` has no such parameter. Community reports describe
[historical merges](https://github.com/orgs/community/discussions/61107#discussioncomment-6671872)
and [new branch failures](https://github.com/orgs/community/discussions/80952).
These reports do not establish GitHub's traversal algorithm.

## Standing rules

Use active repository branch [rulesets with cumulative enforcement](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets#about-rule-layering).
The scope is `refs/heads/release/*-synology`. The [wildcard](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/creating-rulesets-for-a-repository#using-fnmatch-syntax)
matches one path component. Membership lists contain unique literal full refs.

| Ruleset | Scope | Rules | Bypass |
| --- | --- | --- | --- |
| Integrity `21244761` | Entire pattern | `required_signatures`, `deletion`, `non_fast_forward` | Empty |
| Workflow `21299880` | Unchanged | `pull_request`, `required_status_checks` for `synology-product` | Existing owner only |
| Creation | Entire pattern | `creation` only | Owner only |
| Update lock | Pattern excluding unlocked refs | `update` with `parameters.update_allows_fetch_and_merge=false` | Empty |
| Linear history | Enrolled refs only | `required_linear_history` | Empty |

The owner entry is `User` ID `169643290` (`a-t-eight`) with mode `always`.
Its scope is the entire containing ruleset. Keeping [creation](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets#restrict-creations)
separate prevents the entry from authorizing locked updates. GitHub cannot
bind that entry to a particular seed SHA. Verify the approved base separately.

**Every lock exclusion must have effective linear coverage.** At rest the
two lists must match the reviewed inventory. Never pre-enroll an absent ref.
A closed release remains immutable.

## Migration and enrollment

1. Serialize ref and policy administration. Snapshot every matching ref and
   SHA, protections, ruleset IDs, settings and versions. At r5 the six
   `release/` branches had suffix `-synology` and stems `v1.98.9`,
   `v1.98.9-r2`, `v1.106.7-r2`, `v1.106.7-r3`, `v1.106.7-r4` and
   `v1.106.7-r5`. Reconcile any drift before proceeding. Reserve three slots
   under GitHub's [75 rulesets per repository](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets).
   The REST schema gives no roster capacity guarantee. Stop on truncation or rejection.
2. Add creation, the default update lock excluding the verified inventory,
   and exact linear coverage for the same inventory. Verify all three and
   [effective rules](https://docs.github.com/en/rest/repos/rules#get-rules-for-a-branch)
   for each existing ref and a future absent name. Only then remove the
   linear rule from `21244761`. Preserve all remaining settings and recheck.
3. For each new candidate verify the owner, repository, upstream tag and
   commit, sealed evidence, signed work tip and linear downstream range.
   Confirm absence and effective lock before [creating the exact ref](https://docs.github.com/en/rest/git/refs#create-a-reference).
   Verify the resulting ref and a fresh [rule suite](https://docs.github.com/en/rest/repos/rule-suites)
   binding repository, actor, ref, zero old SHA and approved new SHA.
   Attribute any bypass to the specific authorized rule. Reject unexplained results.
4. Add only that ref to linear inclusions. Require effective linear history
   **and** the update lock together. Then exclude only that ref from the
   lock. Recheck both lists, every ref, all effective rules and the unchanged
   base before opening a draft. Retain both push and PR product checks.

## Interruption and qualification

GitHub [does not guarantee conditional writes](https://docs.github.com/en/rest/using-the-rest-api/best-practices-for-using-the-rest-api#use-conditional-requests)
for ruleset updates. Compare complete policy before and after each write.
Stop if pagination prevents a complete inventory. A [hidden bypass list](https://docs.github.com/en/rest/repos/rules#get-a-repository-ruleset)
is unknown. Preserve receipts outside the checkout. A timeout can follow a
successful write. Stop, inspect live refs, ruleset history and suites, and
resume only from a verified transition. Never replay stale settings or
delete an unexpected ref. For rollback, restore and verify wildcard linear
history before retiring any replacement coverage.

## Qualification evidence

The disposable Git receiver used the pinned v1.106.7 upstream commit and
the 25 signed r5 commits. Its 27 cases exercised real Git transactions with
modeled GitHub policy, actor and CI inputs. The local receiver refused
premature updates, a new merge, an unsigned commit, a forced rewind and
deletion. A signed fast-forward kept every original commit.

A separate public GitHub lab used synthetic commits only. Actions were off.
A fixture status recorded a check of the signed child, parent, file tree,
diff and Git object integrity. No product workflow ran there. On the same
two-parent seed, the original wildcard rule rejected creation and the
layered rules accepted it. The creation suite attributed its sole bypass
to the owner on the creation rule. GitHub rejected the signed update both
before enrollment and while the two rules overlapped. After unlock GitHub
accepted the signed update, then rejected a new signed merge and an
unsigned update. Recovery checks used fresh reads after suppressing the
membership response bodies. Offline tests also simulate lost responses.

The lab is a standalone repository. GitHub omitted the update parameter
block even when the request set `update_allows_fetch_and_merge` to false.
The [GitHub Terraform provider](https://github.com/integrations/terraform-provider-github/blob/main/docs/resources/repository_ruleset.md)
also describes that parameter as specific to forks. The unadapted check
stopped before writing. The lab harness pinned its own repository, rules,
legacy name and synthetic source, and mapped that specific omission to
false only after checking the lab had no parent. The production helper
requires explicit false. The real fork returned that value for the r5
temporary lock. A missing or true value must stop migration.

This evidence separates local provenance from hosted enforcement. A
second human account, a real network interruption and a live fork
migration were outside the experiment. The next approval is for migration
only after fresh inspection of the fork and its complete roster. Keep
the current procedure available until those checks and migration pass.
