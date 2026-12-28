# Scripts

Planned script groups:

- `patch/` — export, apply, refresh and compare patch series
- `build/` — build and inspect candidate SPKs
- `nas/` — human-invoked installation and acceptance tooling

## Release tools

- `release/prepare-version.sh` — plan a candidate from explicit upstream and
  accepted source pins, then create and configure its worktree on confirmation.
- `release/validate-release.sh` — verify signed source and patch replay.
- `release/build-candidate.sh` — reproduce a recorded candidate into a new
  external output directory and verify its package identities.

## NAS tools

- `nas/validate-synology-runtime.sh` — validate an installed Synology Tailscale
  package using bootstrap state, LocalAPI, PID files, `/proc` command lines,
  persistent state and required netfilter chains.
