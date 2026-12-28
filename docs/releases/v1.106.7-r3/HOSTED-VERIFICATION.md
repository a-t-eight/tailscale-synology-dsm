# v1.106.7-r3 hosted source verification

**Unaccepted corrected candidate.** [Source PR #17](https://github.com/a-t-eight/tailscale-synology-dsm/pull/17)
was open as a draft at the 2026-12-28 14:55 UTC readback, with auto-merge
unset. Its work ref advanced by one signed commit, from `4d31ddf007e934018ce6c766d1e08b0587b01b29` to the corrected source
below. [Source PR #16](https://github.com/a-t-eight/tailscale-synology-dsm/pull/16)
remains the open r2 draft. [Corrected local verification](README.md)

## Corrected source and protected base

| Field | Observed value |
| --- | --- |
| Repository | `a-t-eight/tailscale-synology-dsm` |
| PR #17 work ref | `refs/heads/work/v1.106.7-r3-synology` |
| Signed head | `597aefc4008074c716be4e98a58f100885aa7cb4` |
| Signed head tree | `714280ee23faf32d22ee4c900f613651b0c61a23` |
| Protected release ref | `refs/heads/release/v1.106.7-r3-synology` |
| PR #17 base and protected release tip | `d2641f8fb86254fe12d145ff57e6846603ef0257` |
| GitHub test merge SHA | `77305f805927dadfc7b8626fde03931a3e6da97e` |
| GitHub test merge tree | `714280ee23faf32d22ee4c900f613651b0c61a23` |
| PR status | `mergeable: true`, `mergeable_state: clean`, draft, `auto_merge: null` |
| Review readback | 0 GitHub reviews and 0 review threads |
| Corrected evidence `SHA256SUMS` SHA-256 | `cfc35144319bd7635f786ec5622081b7910738c6dea1b55ac414c5b568363215` |

All thirteen hosted downstream commits match the signed local chain in
order, including each parent, tree, signature and sign-off. The GitHub test
merge has the pinned base and corrected head as parents and reproduces the
corrected tree. The refreshed draft PR body records the corrected evidence
seal and the new run and job IDs. [Sealed candidate identity](../../../tests/releases/v1.106.7-r3/release-identity.yaml)
· [Hosted PR commits](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/pulls/17/commits)
· [Hosted test merge object](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/git/commits/77305f805927dadfc7b8626fde03931a3e6da97e)

The protected release tip remains at the upstream base created in the
original round. Integrity ruleset `21244761` remains at version `64944760`
and workflow ruleset `21299880` at `64926138`, with all six rules effective.
The correction advanced only the work ref and required no further creation
exception. [Integrity history](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/rulesets/21244761/history)
· [Workflow history](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/rulesets/21299880/history)

## Original branch creation and prior checks

The original protected creation was approved for the exact release ref and
upstream base after ordinary creation was rejected solely on required
linear history. Suite `6143119610` passed with temporary lock `30709634`.
The helper restored the permanent rules and removed the temporary lock.
The verified receipts remain in `tailscale-synology-dsm-v1.106.7-r3-artifacts`.
[Original successful suite](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/rulesets/rule-suites/6143119610)

| Original receipt | SHA-256 |
| --- | --- |
| `hosted-preflight.jsonl` | `f921f159b0f903c12ba4c40d60596cade625f3ca38af8197209046b44d852cdc` |
| `hosted-preparation.jsonl` | `ed025c67de171da5cb5252cb78022117b3f930b90d6c36a7b5c8cbd5d1b54f1f` |

These receipts bind the earlier head `4d31ddf007e934018ce6c766d1e08b0587b01b29`
and evidence seal `e7208ea40be5873098d156c5d221e7b2ee0951a0f244be48113ae26371c05f74`.
Signed control commit `2552d649f6d1e46636da14826bfcd8a9ef0b4de9` preserves the
full branch-creation audit, rule restoration and initial hosting results.
Read that original record with
`git show 2552d649f6d1e46636da14826bfcd8a9ef0b4de9:docs/releases/v1.106.7-r3/HOSTED-VERIFICATION.md`.

Both original required jobs passed. The original optional vet job reported
ten `subtestnames` diagnostics on the labels in
`TestSynologyNetfilterRetriesFailedInitialSet`. The corrected commit replaces
spaces with underscores in those ten labels. The twelve preceding commits
are identical. [Original vet job](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52312397925/job/161785996607)
· [Signed label correction](https://github.com/a-t-eight/tailscale-synology-dsm/commit/597aefc4008074c716be4e98a58f100885aa7cb4)

## Required hosted checks for the corrected head

Workflow `340393288` defines the required `synology-product` job on the exact
work-branch push and on the draft release-branch pull request. GitHub Actions
is app ID `15368`. [Candidate workflow](https://github.com/a-t-eight/tailscale-synology-dsm/blob/597aefc4008074c716be4e98a58f100885aa7cb4/.github/workflows/synology-product.yml)

| Event | Run ID | Job and check-run ID | Check suite ID | Result |
| --- | --- | --- | --- | --- |
| Exact work-branch `push` | [52318737758](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52318737758) | [161807701189](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52318737758/job/161807701189) | `141468302443` | `success`, attempt 1 |
| PR #17 `pull_request` | [52318747255](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52318747255) | [161807736041](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52318747255/job/161807736041) | `141468329889` | `success`, attempt 1 |

Both jobs checked out the exact signed head `597aefc40`, verified version
`1.106.7`, passed all nine focused Go packages and finished with a clean
checkout. GitHub exposed both required check runs on the signed head.
`gh pr checks --required` reported both passing. The test merge had zero
required check runs for this context. Both SHAs had zero legacy statuses.

## Optional compatibility diagnostics

All six portable jobs passed on attempt 1 against the exact PR test-merge
revision above. Across the required and portable sets, all eight executed
jobs passed.

| Workflow | Run ID | Job ID | Result |
| --- | --- | --- | --- |
| Tailscale vet | [52318747477](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52318747477) | `161807736010` | `success`, attempt 1 |
| checklocks | [52318747279](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52318747279) | `161807735728` | `success`, attempt 1 |
| natlab-basic | [52318747073](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52318747073) | `161807733785` | `success`, attempt 1 |
| golangci-lint | [52318747094](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52318747094) | `161807735335` | `success`, attempt 1 |
| GitHub Actions security lint | [52318747256](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52318747256) | `161807734422` | `success`, attempt 1 |
| Dockerfile build | [52318747332](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52318747332) | `161807734334` | `success`, attempt 1 |

Tailscale vet invoked `/tmp/vettool` for the packages selected by
`listpkgs --ignore-3p` and emitted zero diagnostics. NAT lab's
`TestEasyEasy` passed in 15.01 seconds. The Dockerfile workflow's `deploy`
job ran `docker build .`. [Dockerfile workflow](https://github.com/a-t-eight/tailscale-synology-dsm/blob/597aefc4008074c716be4e98a58f100885aa7cb4/.github/workflows/docker-file-build.yml)

On synchronize, the separate opt-in NAT lab run skipped its conditional
job because the `run-natlab-tests` label was absent. That planned skip is
excluded from the count of portable jobs. The inherited `test.yml` workflow
remains manually disabled. [Opt-in NAT lab run](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52318747198)
· [Inherited CI workflow](https://github.com/a-t-eight/tailscale-synology-dsm/actions/workflows/test.yml)

## Outstanding acceptance gates

Both independent source reviews cleared the exact signed correction.
The verified source is ready for an exact signed fast-forward from the
protected base `d2641f8fb86254fe12d145ff57e6846603ef0257` to
`597aefc4008074c716be4e98a58f100885aa7cb4`, subject to a separate owner
integration decision through the protected procedure. That decision is
pending. DSM hardware acceptance is pending for the corrected sideload
SPK on DS920+ and DSM 7.4.1.
[Local hardware checks](README.md#pending-dsm-hardware-checks)
