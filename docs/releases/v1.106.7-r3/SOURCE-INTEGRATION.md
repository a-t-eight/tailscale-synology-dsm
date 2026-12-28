# v1.106.7-r3 signed source integration

The protected release ref advanced to the exact reviewed signed head on
2026-12-28. GitHub marked [source PR #17](https://github.com/a-t-eight/tailscale-synology-dsm/pull/17)
merged at 15:42:22 UTC. The r3 package remains an unaccepted candidate
pending DSM hardware checks. [Corrected local verification](README.md)
· [Hosted source verification](HOSTED-VERIFICATION.md)

## Reviewed source and owner authorization

| Field | Verified value |
| --- | --- |
| Repository | `a-t-eight/tailscale-synology-dsm`, ID `1308962209` |
| Protected release ref | `refs/heads/release/v1.106.7-r3-synology` |
| Authorized previous tip | `d2641f8fb86254fe12d145ff57e6846603ef0257` |
| Signed head and integrated tip | `597aefc4008074c716be4e98a58f100885aa7cb4` |
| Signed head and integrated tree | `714280ee23faf32d22ee4c900f613651b0c61a23` |
| Prior work ref | `refs/heads/work/v1.106.7-r3-synology` |
| Pre-integration GitHub test merge | `77305f805927dadfc7b8626fde03931a3e6da97e` |
| Evidence `SHA256SUMS` SHA-256 | `cfc35144319bd7635f786ec5622081b7910738c6dea1b55ac414c5b568363215` |
| Reviewed signed control commit | `2cfc0a61a0ea68e2749a6fed5cb2ac6145faca87` |

At 15:39:13 UTC, `a-t-eight` (GitHub user ID `169643290`) recorded personal
approval for one non-forced fast-forward of the exact release ref. The
approval binds the PR, base, head, tree, all thirteen ordered signed
commits, local evidence seal and required hosted checks. GitHub recorded
zero approving reviews, which satisfies the configured minimum. The owner
decision is recorded separately from that review count.

The owner authorized use of the existing owner-only workflow allowance in
ruleset `21299880` for the exact ref update. The direct fast-forward
preserved the reviewed commit IDs and their signatures. The approved scope
required the hosted checks to pass and all integrity rules in `21244761`
to apply. [Signed source integration runbook](../../runbooks/source-release-integration.md)

## Fresh preflight

The offline rehearsal verified the scoped upstream tag and pinned signer
trust, the candidate seal, all thirteen linear signatures and sign-offs,
and mail replay to the exact reviewed tree. It simulated the exact ref
update and rejected a stale expected base. The retained SPKs, signed-source
bundle and verification receipts passed SHA-256 checks.

Live preflight at 15:41:36 UTC confirmed the draft PR, protected base,
exact signed work tip, synthetic merge parents and matching tree, and
active protections. Both required check runs were successful on the
signed head under workflow `340393288` and GitHub Actions app `15368`.
Each first-attempt job verified the exact source and ran all nine focused
Go packages. [Corrected required checks](HOSTED-VERIFICATION.md#required-hosted-checks-for-the-corrected-head)

| Required event | Run ID | Job and check-run ID | Check suite ID |
| --- | --- | --- | --- |
| Work-branch `push` | `52318737758` | `161807701189` | `141468302443` |
| PR #17 `pull_request` | `52318747255` | `161807736041` | `141468329889` |

## Protected update and readback

After comparing the advertised old ref to the authorized base, the owner
made one ordinary, non-forced Git push of the explicit release ref with tag
following disabled. The push ran from 15:42:10 to 15:42:22 UTC and exited
with status 0. Rule suite `6144922246` binds the exact actor, ref and old
and new SHAs. GitHub records the suite as `bypass` because the
`pull_request` evaluation failed for the direct update and the existing
owner allowance applied. The `required_status_checks` evaluation passed.
[Integration rule suite](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/rulesets/rule-suites/6144922246)

| Rule source | Rule | Evaluation |
| --- | --- | --- |
| Integrity `21244761` | Required signatures | Pass |
| Integrity `21244761` | Required linear history | Pass |
| Integrity `21244761` | Non-fast-forward protection | Pass |
| Integrity `21244761` | Deletion protection | Pass |
| Workflow `21299880` | Required status checks | Pass |
| Workflow `21299880` | Pull request | Failed evaluation, existing owner allowance used |
| Repository secret scanning | Secret scanning | Pass |

Readback at 15:43:04 UTC verified all thirteen original commits and their
signatures, the integrated tree, and all six effective branch rules.
Integrity `21244761` retained policy version `64944760` and workflow
`21299880` retained `64926138`. The policies and release-tag inventory
matched preflight. [Integrity history](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/rulesets/21244761/history)
· [Workflow history](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/rulesets/21299880/history)

GitHub reported PR #17 closed and merged with merge commit
`597aefc4008074c716be4e98a58f100885aa7cb4`. The timeline recorded merge at
15:42:22 UTC, closure at 15:42:23 UTC and remote work-ref deletion at
15:42:24 UTC. The repository had `delete_branch_on_merge` enabled. The
initial two-ref readback wrapper returned status 1 because the work ref
had been removed. The independent release-ref and timeline checks confirmed
the successful push and automatic deletion. The local signed worktree and
bundle retain the exact source. [PR timeline](https://github.com/a-t-eight/tailscale-synology-dsm/pull/17)

[PR #16](https://github.com/a-t-eight/tailscale-synology-dsm/pull/16) remained
an open draft. All other refs matched the prior inventory. The operational
release is [v1.98.96-r2](../v1.98.96-r2/README.md). Acceptance of the r3
sideload on DS920+ and DSM 7.4.1 remains a separate hardware gate.
[Pending DSM hardware checks](README.md#pending-dsm-hardware-checks)

## Retained integration receipts

The owner record, offline rehearsal, preflight, rule suite and terminal
readback are retained on Docker-01 under
`/home/ateight/development/tailscale-synology-dsm-v1.106.7-r3-integration-597aefc40`.
Their `SHA256SUMS` file has SHA-256
`254e3604d755500b1a9579c495830ef64e8227b0d11c2cb1b410ac974e384e5a`.

| Receipt | SHA-256 |
| --- | --- |
| `owner-authorization.json` | `d3833e894dbdb82b66c6b5fedffc08975839c3ef94678d468be57075cddc015d` |
| `fresh-offline-rehearsal.log` | `2f09f8ef2203cf17cc3a8559a3251891d58d958ddac6ba4ef8649b7b4d4c0c9b` |
| `preflight.json` | `f03413263f7cbd2b11c2df6817a34af37adc630f150ea2b8c9904a90353362f6` |
| `rule-suite-6144922246.json` | `b388cd04c11923902d7705c021a68f2f455ab166c295e159c9c98a425a66595e` |
| `readback.json` | `3af06c0ffa1599154a16c8a3ea91239fef9505bf610051b0c4f69aaf16fc5088` |
