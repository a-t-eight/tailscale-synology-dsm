#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
CONTROL_WORKTREE="$(cd "$SCRIPT_DIR/../.." && pwd -P)"

# shellcheck source=common.sh
. "$SCRIPT_DIR/common.sh"

usage() {
  echo 'Usage: bash scripts/release/verify-upstream-tag.sh --source-repo PATH --manifest PATH'
}

fail() {
  release_fail "$1"
  exit 1
}

source_repo=""
manifest=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --source-repo | --manifest)
      [ "$#" -ge 2 ] || fail "$1 requires a path"
      case "$1" in
        --source-repo) source_repo="$2" ;;
        --manifest) manifest="$2" ;;
      esac
      shift
      ;;
    --help | -h)
      usage
      exit 0
      ;;
    *) fail "unsupported option: $1" ;;
  esac
  shift
done

if [ -z "$source_repo" ] || [ -z "$manifest" ]; then
  usage >&2
  exit 2
fi
release_require_worktree "$source_repo"
for command_name in git python3 ssh-keygen; do
  release_require_command "$command_name"
done

# Scope this checked-in evidence to the exact upstream tag and object.
repository="$(release_manifest_get "$manifest" upstream.repository)"
tag="$(release_manifest_get "$manifest" upstream.tag)"
commit="$(release_manifest_get "$manifest" upstream.commit)"
tag_object="$(release_manifest_get "$manifest" upstream.tag_object)"
[ "$repository" = tailscale/tailscale ] && [ "$tag" = v1.106.7 ] ||
  fail "no pinned tag evidence for $repository $tag"
[ "$tag_object" = 6e0a772fa5d9d98389f6d118a464d6e7a571eb9d ] ||
  fail "manifest upstream tag object differs from the pin"
[ "$commit" = d2641f8fb86254fe12d145ff57e6846603ef0257 ] ||
  fail "manifest upstream commit differs from the pin"
tree=7bd330d8483b8377290c47d0d68bc25aad60faeb
principal=nick@tailscale.com
fingerprint=SHA256:4X7QKZpmXLkns4z0XcXcUmifM/jruCmFyJnJIVmdUNo

git_source() {
  GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL='' \
    release_clean_git --no-replace-objects -C "$source_repo" "$@"
}

evidence="$CONTROL_WORKTREE/release/upstream/$tag"
object_file="$evidence/tag-object"
key_file="$evidence/nickoneill.pub"
[ -s "$object_file" ] && [ -s "$key_file" ] || fail 'pinned upstream tag evidence is missing'
[ "$(git_source hash-object -t tag --stdin < "$object_file")" = "$tag_object" ] ||
  fail 'pinned annotated tag object ID does not match'
tag_headers="$(printf 'object %s\ntype commit\ntag %s\ntagger %s\n' \
  "$commit" "$tag" "Nick O'Neill <$principal> 1797448327 -0800")"
[ "$(sed -n '1,4p' "$object_file")" = "$tag_headers" ] ||
  fail 'annotated tag headers do not match the pinned commit, name and tagger'

public_key="$(cat "$key_file")"
[[ "$public_key" =~ ^ssh-ed25519\ [A-Za-z0-9+/]+=*$ ]] ||
  fail 'pinned upstream public key must contain one Ed25519 key'
key_details="$(ssh-keygen -E sha256 -lf "$key_file" 2> /dev/null)" ||
  fail 'pinned upstream public key is invalid'
read -r _ observed_fingerprint _ <<< "$key_details"
[ "$observed_fingerprint" = "$fingerprint" ] ||
  fail 'pinned upstream public key fingerprint does not match'

begin='^-----BEGIN SSH SIGNATURE-----$'
ssh-keygen -Y verify \
  -f <(printf '%s namespaces="git" %s\n' "$principal" "$public_key") \
  -I "$principal" -n git \
  -s <(sed -n "/$begin/,\$p" "$object_file") \
  < <(sed "/$begin/,\$d" "$object_file") > /dev/null 2>&1 ||
  fail 'upstream tag SSH signature verification failed'

ref="refs/tags/$tag"
ref_status=0
git_source show-ref --exists "$ref" 2> /dev/null || ref_status=$?
case "$ref_status" in
  0)
    if [ "$(git_source show-ref --hash --verify "$ref")" != "$tag_object" ] ||
      ! cmp -s "$object_file" <(git_source cat-file tag "$tag_object"); then
      fail 'local upstream tag differs from the pinned annotated object'
    fi
    local_tag=matched
    ;;
  2) local_tag=absent ;;
  *) fail 'could not determine whether the local upstream tag exists' ;;
esac

commit_hash="$(git_source cat-file commit "$commit" | git_source hash-object -t commit --stdin)" ||
  fail 'pinned upstream commit is unavailable locally'
[ "$commit_hash" = "$commit" ] || fail 'local upstream commit bytes differ from the pin'
[ "$(git_source rev-parse --verify "$commit^{tree}")" = "$tree" ] ||
  fail 'upstream commit tree does not match the pin'
tree_hash="$(git_source cat-file tree "$tree" | git_source hash-object -t tree --stdin)" ||
  fail 'pinned upstream tree is unavailable locally'
[ "$tree_hash" = "$tree" ] || fail 'local upstream tree bytes differ from the pin'

printf 'Upstream tag: %s\nUpstream tag object: %s\nUpstream commit: %s\nUpstream tree: %s\n' \
  "$tag" "$tag_object" "$commit" "$tree"
printf 'Upstream SSH key fingerprint: %s\nLocal tag: %s\n' "$fingerprint" "$local_tag"
release_pass 'exact upstream tag and scoped SSH signature verified.'
