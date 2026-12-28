# Tailscale v1.106.7 upstream tag evidence

Retrieved on 2026-12-28 UTC. This evidence is scoped to one annotated tag.

| Field | Verified value |
| --- | --- |
| Repository and ref | `tailscale/tailscale`, `refs/tags/v1.106.7` |
| Annotated tag object | `6e0a772fa5d9d98389f6d118a464d6e7a571eb9d` |
| Tagger | Nick O'Neill `<nick@tailscale.com>`, 2026-12-16 19:12:07 UTC |
| Peeled commit | `d2641f8fb86254fe12d145ff57e6846603ef0257` |
| Commit tree | `7bd330d8483b8377290c47d0d68bc25aad60faeb` |
| GitHub release author | `nickoneill` (account ID `49688`, release ID `485492982`) |
| Ed25519 public key fingerprint | `SHA256:4X7QKZpmXLkns4z0XcXcUmifM/jruCmFyJnJIVmdUNo` |

`tag-object` contains the exact bytes returned by `git cat-file tag`. The
official upstream Git ref matches the recorded object and peeled commit. The
GitHub tag API supplies the same payload and signature bytes, and the commit
API confirms the tree. [Upstream ref](https://api.github.com/repos/tailscale/tailscale/git/ref/tags/v1.106.7),
[annotated object](https://api.github.com/repos/tailscale/tailscale/git/tags/6e0a772fa5d9d98389f6d118a464d6e7a571eb9d),
[commit](https://api.github.com/repos/tailscale/tailscale/git/commits/d2641f8fb86254fe12d145ff57e6846603ef0257).

`nickoneill.pub` contains the single public authentication key matching the
fingerprint above. It was obtained independently from the GitHub release
author's public profile keys. OpenSSH verifies the exact payload in the `git`
namespace with this key. [Release author](https://api.github.com/repos/tailscale/tailscale/releases/tags/v1.106.7),
[profile keys](https://github.com/nickoneill.keys).

The Go module proxy reports `https://github.com/tailscale/tailscale` as the
origin URL, `refs/tags/v1.106.7` as the origin ref and
`d2641f8fb86254fe12d145ff57e6846603ef0257` as the origin hash.
[Go module version](https://proxy.golang.org/tailscale.com/@v/v1.106.7.info).

GitHub reports `verified: false` and `reason: unknown_key`. The account's
public SSH signing key list was empty when checked. Tailscale's formal
authorization of this key for release signing is unconfirmed.
[GitHub tag verification](https://api.github.com/repos/tailscale/tailscale/git/tags/6e0a772fa5d9d98389f6d118a464d6e7a571eb9d),
[GitHub signing keys](https://api.github.com/users/nickoneill/ssh_signing_keys).
