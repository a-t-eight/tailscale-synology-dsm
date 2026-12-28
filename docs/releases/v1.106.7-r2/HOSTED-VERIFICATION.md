# v1.106.7-r2 hosted source verification

**Unaccepted candidate.** The release branch remains at the upstream base.
[Source PR #16](https://github.com/a-t-eight/tailscale-synology-dsm/pull/16)
was open and draft at the 2026-12-28 readback, with auto-merge disabled.
This record supplements the [sealed local verification](README.md).

## Source and review identity

| Field | Observed value |
| --- | --- |
| Repository | `a-t-eight/tailscale-synology-dsm` |
| Work ref | `refs/heads/work/v1.106.7-r2-synology` |
| PR #16 head and hosted work tip | `73e01ac9e07bd2495521894d915cedc286b0f8e2` |
| Signed head tree | `c291723239335bb9501b3d4cffabcbf1559b454c` |
| Release ref | `refs/heads/release/v1.106.7-r2-synology` |
| PR #16 base and protected release tip | `d2641f8fb86254fe12d145ff57e6846603ef0257` |
| GitHub test merge SHA | `583d65a8e60a624a346ee2c4f16e24def4d823d7` |
| Test merge tree | `c291723239335bb9501b3d4cffabcbf1559b454c` |
| PR mergeability readback | `mergeable: true`, `mergeable_state: unstable`, `merged: false`, `auto_merge: null` |
| Sealed evidence `SHA256SUMS` SHA-256 | `dd5e4fcd78f4ccc5974e6078d72f91a37521b841d753943cb5ec1b0ab01f25ec` |

The test merge has the pinned base and signed head as its two parents. GitHub
reports valid signatures for the six ordered PR commits, which match the
sealed source stack. The test merge is a GitHub-generated test revision.
Any future owner-authorized promotion must preserve the original signed
commits and their exact head. [Sealed candidate identity](../../../tests/releases/v1.106.7-r2/release-identity.yaml)
· [Hosted PR commits](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/pulls/16/commits)
· [Hosted test merge object](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/git/commits/583d65a8e60a624a346ee2c4f16e24def4d823d7)

## Protected creation of the release base

Both rule suites were recorded for `a-t-eight` (GitHub user ID `169643290`)
and the exact release ref above. Both show an all-zero old SHA and the
approved upstream commit as the new SHA.

- At 11:58:24 UTC, suite `6140647159` rejected ordinary creation solely on
  `required_linear_history` in integrity ruleset `21244761`. The pinned
  upstream history contains 28 merge commits. The downstream range from
  the upstream base to the signed candidate head adds zero. Signature,
  deletion, non-fast-forward, PR and required-status evaluations passed.
  [Rejected creation suite](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/rulesets/rule-suites/6140647159)
- The owner authorized a one-time creation at that exact ref and SHA.
  Temporary ruleset `30700425` applied only to that ref and enforced
  signatures, blocked updates, deletion and non-fast-forward changes, and
  had an empty bypass list. The permanent integrity ruleset stayed active
  and temporarily excluded only that exact ref. Suite `6140716948` passed
  at 12:02:13 UTC with the temporary lock in force and workflow ruleset
  `21299880` in effect. [Passed creation suite](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/rulesets/rule-suites/6140716948)
- Integrity ruleset `21244761` moved from version `64926098` to the
  exact-ref exclusion at `64929094` and back to the original policy at
  `64929103`. The temporary lock was removed after restoration. Live
  verification showed the four mandatory integrity rules effective for the
  release branch, an empty integrity bypass list, and a 404 for the retired
  lock. Workflow ruleset `21299880` held version `64926138`. Its PR and
  `synology-product` requirements and the sole owner workflow bypass
  stayed in effect throughout. [Integrity version history](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/rulesets/21244761/history)
  · [Workflow ruleset history](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/rulesets/21299880/history)
  · [Source release integration runbook](../../runbooks/source-release-integration.md)

## Required hosted checks

Workflow `340393288` uses the candidate's
[`.github/workflows/synology-product.yml`](https://github.com/a-t-eight/tailscale-synology-dsm/blob/73e01ac9e07bd2495521894d915cedc286b0f8e2/.github/workflows/synology-product.yml).
It runs on a push to the exact candidate work branch and on release-branch
pull requests. The commit checked out for each of these jobs was the exact
signed head in the identity table. Both attempt 1 jobs passed source and
version checks, Synology shell checks and focused Go tests.

| Event | Run ID | Job and check-run ID | Check suite ID | Result |
| --- | --- | --- | --- | --- |
| Exact work-branch `push` | [52290065531](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52290065531) | [161711169887](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52290065531/job/161711169887) | `141388235344` | `success` |
| PR #16 `pull_request` | [52290804373](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52290804373) | [161713622145](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52290804373/job/161713622145) | `141390309757` | `success` |

The API returned those two `synology-product` check runs from GitHub Actions
(app ID `15368`) on the signed head and zero for that context on the test
merge SHA. Match the event, check source, ref, SHA and review state again
before the owner authorizes a fast-forward. The
[accepted workflow catalogue](../../governance/automation.md#workflow-catalogue)
describes the prior accepted source from the operational manifest.

## Optional compatibility diagnostics

The six other successful PR workflows are recorded below. They supply
additional diagnostic evidence for the same PR and head.

| Workflow | Run ID | Job ID |
| --- | --- | --- |
| Dockerfile build | [52290804389](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52290804389) | `161713622848` |
| natlab-basic | [52290804340](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52290804340) | `161713623417` |
| tailscale.com/cmd/vet | [52290804318](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52290804318) | `161713621972` |
| golangci-lint | [52290804311](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52290804311) | `161713622195` |
| checklocks | [52290804258](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52290804258) | `161713621810` |
| security lint GitHub Actions with zizmor | [52290804223](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52290804223) | `161713621543` |

After the last portable job, `test (amd64)` (`161713981039`), succeeded at
12:24:49 UTC, the owner-authorized fork disable of workflow `340329149`
(`.github/workflows/test.yml`) returned HTTP 204 at 12:25:19 UTC. The
fork record read back `disabled_manually`. The corresponding Tailscale
upstream workflow `48121424` read back `active`. The candidate YAML and
accepted-source catalogue retain their versioned definitions.

The optional
[CI run 52290804317](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52290804317)
was still queued with three unassigned Windows jobs and no available
`ci-windows-github-1` runner. The hosted macOS job `161713980693` had
already been cancelled at 12:19:55 UTC after unsuccessful runner
acquisition, with a capacity notice for macOS arm64. Ordinary cancellation
of the exact run returned HTTP 202 at 12:25:59 UTC. Attempt 1 reached
`completed/cancelled` at 12:26:07 UTC. Its 50 recorded jobs include 44
successes, the three cancelled Windows jobs and the earlier macOS
cancellation. The two aggregate failures, `merge_blocker` (`161726257323`)
and `check_mergeability` (`161726257378`), reported the cancelled Windows
result and abandoned macOS result. The required Synology product jobs
remained successful.

## Outstanding acceptance gates

The sole owner still needs to review the exact protected PR and signed
source, resolve review threads, and separately authorize the exact
fast-forward. DSM hardware acceptance is pending for the sealed sideload
SPK on DS920+ with DSM 7.4.1. It covers install and upgrade, downgrade and
rollback, attended bootstrap, restart and reboot, TUN recovery, IPv4 and
IPv6 forwarding, netfilter reconciliation and the module dependency.
Production installation and stable publication require separate owner
decisions. The operational release remains
[v1.98.96-r2](../v1.98.96-r2/README.md).
