# Tailscale Synology DSM 1.98.96-r3 historical candidate

The r3 candidate record is preserved in
[PR #15](https://github.com/a-t-eight/tailscale-synology-dsm/pull/15)
at control commit `a1d650844b484f59f7bb7cecf2ae434d41ca5c16`, tree
`3ddc633170f95b0f43b68c4eff6c2a8b0d1600bc`. Its reviewed artifacts and DSM
observations apply to that candidate. The accepted production release
remains [1.98.96-r2](../v1.98.96-r2/README.md).

| Historical record | Identity at the PR head |
| --- | --- |
| Recorded r3 source commit | `f49613eccf9350583cc328183f192a591cd76348` |
| Recorded r3 source tree | `44c0bc3cd3bbcd3eb70cacf34e9611909a38bd10` |
| Seven ordered r3 mail patches | `patches/v1.98.9-r3/series` |
| SHA-256 of r3 patch checksum manifest | `3e09c5afbff53b3b1fbda4ec875c2ffb636bb00d24b906ab64f1544c536974be` |
| SHA-256 of r3 evidence checksum manifest | `6fed67270300e1bf0213818c1a149446e5345d2a9097be3be3b42a7a9ffcd848` |

The original r3 source commit and tree objects were unavailable in the current
checkout during version preparation. The seven mail patches preserve the
recorded changes on top of the historical r2 patch series. Mail patch replay
creates new Git commit identities. A new candidate must independently verify
its source commits, tree, patches, package artifacts and runtime evidence.
