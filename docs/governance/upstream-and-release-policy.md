# Upstream and release policy decisions

The maintainer approved the exact v1.106.7 source identity and the DSM 7
downstream numbering scheme for the unaccepted v1.106.7-r2 candidate.
Local rehearsal and hosted verification provide evidence for a separate
source promotion decision. [Hosted verification](../releases/v1.106.7-r2/HOSTED-VERIFICATION.md)

## Upstream source provenance

The upstream `v1.106.7` release is GitHub release `485492982`, published by `nickoneill` (account ID `49688`). Annotated tag object `6e0a772fa5d9d98389f6d118a464d6e7a571eb9d` peels to `d2641f8fb86254fe12d145ff57e6846603ef0257`. The peeled commit is unsigned and changes only `VERSION.txt` from its verified direct parent `bd219a1824803eebe7d61aa7454d94c684f2d22d`. The Go module proxy and pinned Homebrew formula corroborate the exact commit. Tailscale's distribution version text corroborates the abbreviated tag object, `6e0a772fa`. [GitHub release record](https://api.github.com/repos/tailscale/tailscale/releases/tags/v1.106.7) · [Tag object](https://api.github.com/repos/tailscale/tailscale/git/tags/6e0a772fa5d9d98389f6d118a464d6e7a571eb9d) · [Go module metadata](https://proxy.golang.org/tailscale.com/@v/v1.106.7.info) · [Homebrew formula](https://github.com/Homebrew/homebrew-core/blob/95ebc989f49ad599ca30b9bc41fd5bf0c7798476/Formula/t/tailscale.rb#L5-L7) · [Distribution version](https://pkgs.tailscale.com/stable/version.txt)

The tag verifies with ED25519 fingerprint `SHA256:4X7QKZpmXLkns4z0XcXcUmifM/jruCmFyJnJIVmdUNo`. It independently matches the release author's public GitHub authentication key `154888233`. GitHub reports `unknown_key` for the tag, and the account's public SSH signing-key list is empty. GitHub enrolls keys separately for signing. The same key verified `v1.98.9` and `v1.102.3`, which establishes observed continuity for those tags. [Authentication keys](https://api.github.com/users/nickoneill/keys) · [SSH signing keys](https://api.github.com/users/nickoneill/ssh_signing_keys) · [GitHub SSH key roles](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/adding-a-new-ssh-key-to-your-github-account)

**Approved for this exact upstream tag.** The authorization covers
`tailscale/tailscale` tag `v1.106.7` at object
`6e0a772fa5d9d98389f6d118a464d6e7a571eb9d`, peeled commit
`d2641f8fb86254fe12d145ff57e6846603ef0257` and fingerprint
`SHA256:4X7QKZpmXLkns4z0XcXcUmifM/jruCmFyJnJIVmdUNo`.
Preparation and candidate release validation run the offline verifier before
processing source work or packages. An unsupported tag or a mismatch stops the
operation. Tailscale's formal release-signing authorization for the key remains
unconfirmed. Downstream commits, release tags and checksum signatures use this
repository's existing protected signer trust. The exact signed object, public
key and corroborating sources are retained with the verifier.
[Upstream tag evidence](../../release/upstream/v1.106.7/README.md)

Tailscale uses `distsign` for its distribution artifacts. Synology deprecated
its GPG package-signing mechanism for DSM 7, and SynoCommunity verifies source
downloads against archive checksums. Candidate packaging and hardware
acceptance therefore retain the exact built SPK hashes, signed source and the
runtime evidence specified in the release runbooks.
[Tailscale distribution verification](https://github.com/tailscale/tailscale/blob/d2641f8fb86254fe12d145ff57e6846603ef0257/clientupdate/distsign/distsign.go#L4-L37)
· [Synology package signing](https://help.synology.com/developer-guide/toolkit/pack_stage.html)
· [SynoCommunity archive checksums](https://github.com/SynoCommunity/spksrc/blob/f9774a5c54819bb53fdb4e59cda240c2ccfcfbe2/mk/spksrc.build/checksum.mk#L78-L124)

## Downstream DSM build numbers

Synology documents a signed 32-bit numeric component and instructs package authors to increase the build number during an upgrade. The complete comparison algorithm remains unverified. Tailscale uses DSM 7 prefixes `70` and `72` for its two package roles. The upstream package index listed `1.106.6-700106006-dsm7`. The stock `1.106.7` and `1.106.8` numeric examples below are calculated from upstream code. Among the even-minor upstream tags reviewed, the highest observed patch was `10`, and the `v1.106.8` tag exists. SynoCommunity's separate `SPK_REV` and Debian's downstream revision are useful conventions for keeping upstream identity and packaging changes distinct. [Synology INFO fields](https://help.synology.com/developer-guide/synology_package/INFO_necessary_fields.html) · [Tailscale version formula](https://github.com/tailscale/tailscale/blob/d2641f8fb86254fe12d145ff57e6846603ef0257/version/mkversion/mkversion.go#L407-L416) · [DSM prefix change](https://github.com/tailscale/tailscale/pull/13405) · [Package index](https://pkgs.tailscale.com/stable/?mode=json) · [Upstream tags](https://api.github.com/repos/tailscale/tailscale/git/matching-refs/tags/v1.) · [SynoCommunity variables](https://github.com/SynoCommunity/spksrc/wiki/Makefile-variables) · [Debian version policy](https://www.debian.org/doc/debian-policy/ch-controlfields.html#version)

**Approved DSM 7 numbering.** Reserve per-minor offsets `000–099` for
stock builds. Assign each downstream upstream-patch value nine revisions in
offsets `100–999`.

```text
track * 10,000,000 + (M - 1) * 1,000,000 + m * 1,000 + 100 + 9 * p + (r - 1)
```

For the approved DSM 7 package roles, use `track = 70` or `72`,
upstream major `M = 1–10`, even minor `m = 0–998`, upstream patch
`p = 0–99`, and downstream revision `r = 1–9`. The
`1.106.7-r2` candidate uses `700106164` for sideload and
`720106164` for the Package Center reference. Its display version is
`1.106.7`.

The arithmetic check found 900 distinct patch/revision numbers for each of
three representative tracks, 60, 70 and 72. All 15,000 tested
track/major/even-minor buckets had disjoint endpoints within the signed
32-bit range. The prior `patch + revision - 1` calculation yielded 108
distinct offsets for 900 pairs. Track 60 was included in the arithmetic
check. The source retains the upstream DSM 6 build number.

The calculated stock `1.106.8` build has a lower numeric component than
the downstream candidate. A next-free calculation would have collided
with that stock build number. Exhaustion of the reserved domain requires
a separate policy decision. Verify the exact full `INFO` versions and
upgrade, downgrade and Package Center transitions on target DSM hardware
before acceptance.

## Exact signed integration

GitHub documents local PR merge handling under required status checks. Its hosted squash and rebase methods create new commit IDs. The fork's PR #8 preserved an exact 58-commit stack under the rules in effect at that time. Community reports and the Sequoia fast-forward integration practice show why preserving commit identity can matter. Each new integration requires evidence from the effective rulesets at the time of the update. [GitHub status-check troubleshooting](https://docs.github.com/en/pull-requests/how-tos/merge-and-close-pull-requests/troubleshooting-required-status-checks) · [GitHub merge methods](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/about-merge-methods-on-github) · [Fork PR #8](https://github.com/a-t-eight/tailscale-synology-dsm/pull/8) · [Community discussion](https://github.com/orgs/community/discussions/4618) · [Sequoia fast-forward practice](https://github.com/sequoia-pgp/fast-forward)

**Local rehearsal verified.** The rehearsal checks the sealed candidate
identity and evidence, exact source ancestry, original signatures and
patch replay. It moves a scratch ref with the expected old SHA, reads
back the exact signed head and rejects a stale retry.

The owner may personally authorize the exact signed fast-forward after reviewing
the hosted source PR, source identities, sealed evidence and passing checks.
The workflow ruleset `21299880` covers the PR and CI exception available to
`a-t-eight` (GitHub user ID `169643290`). The mandatory signature, linear
history, deletion and fast-forward protections in ruleset `21244761` have an
empty bypass list. Record the owner's decision and the hosted rule-suite
outcome. Keep required validation current and passing even when the owner uses
the workflow exception.

The owner separately authorized seeding the absent v1.106.7-r2 release ref
at the exact upstream commit after the initial branch creation failed only
the inherited linear-history evaluation. The readback confirmed permanent
integrity restoration and removal of the temporary exact-ref lock. The hosted
source PR is a draft, the release ref is at upstream, and the exact candidate
tip passed both required hosted checks. A later owner decision must cover the
exact signed fast-forward using current PR and protection evidence. Hardware
acceptance and stable publication require their own decisions.
[v1.106.7-r2 hosted verification](../releases/v1.106.7-r2/HOSTED-VERIFICATION.md)
· [Source integration runbook](../runbooks/source-release-integration.md)
· [GitHub rule-suite evidence](https://docs.github.com/en/rest/repos/rule-suites)
· [SLSA source requirements](https://slsa.dev/spec/v1.2/source-requirements)
· [SynoCommunity contribution workflow](https://github.com/SynoCommunity/spksrc/blob/f9774a5c54819bb53fdb4e59cda240c2ccfcfbe2/docs/contributing/pull-requests.md)
· [Upstream CI workflow](https://github.com/tailscale/tailscale/blob/d2641f8fb86254fe12d145ff57e6846603ef0257/.github/workflows/test.yml#L13-L21)
