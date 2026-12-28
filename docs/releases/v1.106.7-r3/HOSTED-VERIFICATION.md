# v1.106.7-r3 hosted source verification

**Unaccepted candidate.** The protected release branch is at the pinned
upstream base. The owner opened [Source PR #17](https://github.com/a-t-eight/tailscale-synology-dsm/pull/17)
as a draft on 2026-12-28 at 14:12 UTC. It remained open and draft at the
14:20 UTC readback, with auto-merge unset. This record supplements the
[sealed local verification](README.md).
[Source PR #16](https://github.com/a-t-eight/tailscale-synology-dsm/pull/16)
remains an open draft for r2.

## Source and review identity

| Field | Observed value |
| --- | --- |
| Repository | `a-t-eight/tailscale-synology-dsm` |
| Work ref | `refs/heads/work/v1.106.7-r3-synology` |
| PR #17 head and hosted work tip | `4d31ddf007e934018ce6c766d1e08b0587b01b29` |
| Signed head tree | `f6cdb2506710d2b1ed7869f0c2e1961bbbc5ae04` |
| Release ref | `refs/heads/release/v1.106.7-r3-synology` |
| PR #17 base and protected release tip | `d2641f8fb86254fe12d145ff57e6846603ef0257` |
| GitHub test merge SHA | `fa70146e0ec494876b08b2f550d7ff2a3be89c85` |
| Test merge tree | `f6cdb2506710d2b1ed7869f0c2e1961bbbc5ae04` |
| PR state at 14:20 UTC | `mergeable: true`, `mergeable_state: unstable`, `merged: false`, `auto_merge: null` |
| Review readback | 0 reviews and 0 threads |
| Sealed evidence `SHA256SUMS` SHA-256 | `e7208ea40be5873098d156c5d221e7b2ee0951a0f244be48113ae26371c05f74` |

The hosted PR commits match the twelve signed downstream commits and their
sign-offs in the sealed source stack. The GitHub test merge has the pinned
base and signed head as its two parents and reproduces the signed head tree.
Any future authorized fast-forward must preserve the exact reviewed source
head and signed history. [Sealed candidate identity](../../../tests/releases/v1.106.7-r3/release-identity.yaml)
· [Hosted PR commits](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/pulls/17/commits)
· [Hosted test merge object](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/git/commits/fa70146e0ec494876b08b2f550d7ff2a3be89c85)

## Protected creation of the release base

The signed repository preparation helper ran on Docker-01 through a scoped
SSH transport to the existing authenticated `gh` session. Credentials stayed
with that session. All three suites evaluated the exact release ref under
owner `a-t-eight` (GitHub user ID `169643290`), with an all-zero old SHA and
the approved upstream commit as the new SHA.

- Ordinary creation was rejected by suites `6143029610` at 14:06:29 UTC and
  `6143115200` at 14:10:52 UTC, solely on `required_linear_history` in
  integrity ruleset `21244761`. The upstream history contains 28 merge
  commits, and the signed downstream range adds zero. Signature, deletion,
  non-fast-forward, required-status and pull-request evaluations passed.
  [First rejected suite](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/rulesets/rule-suites/6143029610)
  · [Second rejected suite](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/rulesets/rule-suites/6143115200)
- The owner authorized a one-time exception for the exact release ref and
  upstream SHA. Temporary ruleset `30709634` targeted that ref, required
  signatures, restricted updates and blocked deletion and non-fast-forward
  changes. Its bypass list was empty. The permanent integrity ruleset stayed
  active with a temporary exclusion for the exact r3 release ref. Suite
  `6143119610` passed at 14:11:06 UTC with the temporary lock and workflow
  ruleset `21299880` in effect.
  [Passed creation suite](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/rulesets/rule-suites/6143119610)
- Integrity ruleset `21244761` moved from version `64929103` to the exact-ref
  exclusion at `64944729` and returned to the original policy at `64944760`.
  The helper removed the lock after restoration. The live readback showed
  all six rules effective for the release ref and HTTP 404 for the retired
  lock. Workflow ruleset `21299880` held version `64926138` throughout.
  [Integrity history](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/rulesets/21244761/history)
  · [Workflow history](https://api.github.com/repos/a-t-eight/tailscale-synology-dsm/rulesets/21299880/history)
  · [Source release integration runbook](../../runbooks/source-release-integration.md)

The control receipts bind the owner, exact ref, base, source head and tree,
ordered source commits, and local evidence seal. They are retained in the
external r3 artifact directory.

| Receipt | SHA-256 |
| --- | --- |
| `hosted-preflight.jsonl` | `f921f159b0f903c12ba4c40d60596cade625f3ca38af8197209046b44d852cdc` |
| `hosted-preparation.jsonl` | `ed025c67de171da5cb5252cb78022117b3f930b90d6c36a7b5c8cbd5d1b54f1f` |

## Required hosted checks

Workflow `340393288` runs the candidate's pinned Synology product job on
pushes to the exact work branch and on release-branch pull requests.
GitHub Actions is app ID `15368`.
[Candidate workflow](https://github.com/a-t-eight/tailscale-synology-dsm/blob/4d31ddf007e934018ce6c766d1e08b0587b01b29/.github/workflows/synology-product.yml)

| Event | Run ID | Job and check-run ID | Check suite ID | Result |
| --- | --- | --- | --- | --- |
| Exact work-branch `push` | [52311214266](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52311214266) | [161782021527](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52311214266/job/161782021527) | `141447371421` | `success`, attempt 1 |
| PR #17 `pull_request` | [52312397924](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52312397924) | [161785996560](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52312397924/job/161785996560) | `141450644127` | `success`, attempt 1 |

Both jobs checked out the exact signed head, verified version `1.106.7`,
passed the Synology shell checks and all nine focused Go packages, and
finished with a clean checkout. `gh pr checks --required` reported both
jobs passing. The API readback found both `synology-product` check runs on
the signed head, zero for that context on the test merge SHA, and zero
legacy commit statuses.

## Optional compatibility diagnostics

Five of the six optional jobs passed. Including the two required jobs,
seven of the eight recorded checks passed. The fork's inherited `test.yml`
workflow remains manually disabled.
[Inherited CI workflow](https://github.com/a-t-eight/tailscale-synology-dsm/actions/workflows/test.yml)

| Workflow | Run ID | Job ID | Result |
| --- | --- | --- | --- |
| Dockerfile build | [52312398059](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52312398059) | `161785997166` | `success` |
| checklocks | [52312397890](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52312397890) | `161785997061` | `success` |
| GitHub Actions security lint | [52312397989](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52312397989) | `161785996881` | `success` |
| golangci-lint | [52312397892](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52312397892) | `161785997824` | `success` |
| natlab-basic | [52312397884](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52312397884) | `161785998191` | `success` |
| tailscale.com/cmd/vet | [52312397925](https://github.com/a-t-eight/tailscale-synology-dsm/actions/runs/52312397925) | `161785996607` | `failure` |

The Dockerfile workflow's `deploy` job builds the repository Dockerfile
with `docker build .`.
[Dockerfile workflow](https://github.com/a-t-eight/tailscale-synology-dsm/blob/4d31ddf007e934018ce6c766d1e08b0587b01b29/.github/workflows/docker-file-build.yml)

The NAT lab test `TestEasyEasy` passed in 15.21 seconds on the test-merge
checkout. The optional Tailscale vet job reported ten `subtestnames`
diagnostics. Each points to a table case label with spaces in
`TestSynologyNetfilterRetriesFailedInitialSet`. A future signed revision can
use underscores in those labels.
[Reported source lines](https://github.com/a-t-eight/tailscale-synology-dsm/blob/4d31ddf007e934018ce6c766d1e08b0587b01b29/wgengine/router/osrouter/router_linux_test.go#L812-L821)

## Outstanding acceptance gates

Source acceptance is pending. Hold integration for a signed correction
limited to the ten test labels. The corrected source requires its own
review, required checks, and fresh protection readback. Any fast-forward
requires a separate owner decision through the protected integration
procedure. DSM hardware acceptance is pending for the sealed sideload
SPK on DS920+ and DSM 7.4.1. The [local release record](README.md#pending-dsm-hardware-checks)
identifies the hardware checks and the remaining runtime questions.
Production installation and stable publication require separate decisions.
The operational release is [v1.98.96-r2](../v1.98.96-r2/README.md).
