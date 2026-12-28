# v1.106.7-r3 hosted source verification

**Unaccepted corrected candidate.** Hosted verification for signed source
`597aefc4008074c716be4e98a58f100885aa7cb4` is pending. The local candidate seal is `cfc35144319bd7635f786ec5622081b7910738c6dea1b55ac414c5b568363215`.
[Corrected local verification](README.md)

## Original branch creation and hosted record

The one-time protected creation applied to
`refs/heads/release/v1.106.7-r3-synology` at pinned upstream commit
`d2641f8fb86254fe12d145ff57e6846603ef0257`. Its preflight and preparation
receipts are retained in `tailscale-synology-dsm-v1.106.7-r3-artifacts`.
They bind the earlier head `4d31ddf007e934018ce6c766d1e08b0587b01b29` and earlier evidence seal
`e7208ea40be5873098d156c5d221e7b2ee0951a0f244be48113ae26371c05f74`. The signed control commit `2552d649f6d1e46636da14826bfcd8a9ef0b4de9` preserves the full
creation audit, rule restoration, initial GitHub results and the optional
Tailscale vet finding. Restore that record with
`git show 2552d649f6d1e46636da14826bfcd8a9ef0b4de9:docs/releases/v1.106.7-r3/HOSTED-VERIFICATION.md`.

The earlier [draft PR #17 checks](https://github.com/a-t-eight/tailscale-synology-dsm/pull/17/checks)
in that record apply to `4d31ddf007e934018ce6c766d1e08b0587b01b29`. The ten reported test labels were
corrected in `597aefc4008074c716be4e98a58f100885aa7cb4`. Source review and required GitHub checks must be
verified against that exact corrected head and the protected upstream base.
DSM hardware acceptance remains pending.
