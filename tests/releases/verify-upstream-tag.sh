#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo 'Usage: bash tests/releases/verify-upstream-tag.sh SOURCE_REPO' >&2
  exit 2
fi
CONTROL="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
EXACT_SOURCE="$(cd "$1" && pwd -P)"
FIXTURE="$(mktemp -d)"
trap 'rm -rf -- "$FIXTURE"' EXIT
SOURCE="$FIXTURE/source"
PINNED_CONTROL="$FIXTURE/control"
EVIDENCE="$PINNED_CONTROL/release/upstream/v1.106.7"
MANIFEST="$FIXTURE/input.json"
COMMIT=d2641f8fb86254fe12d145ff57e6846603ef0257
TAG_OBJECT=6e0a772fa5d9d98389f6d118a464d6e7a571eb9d
TAG_REF=refs/tags/v1.106.7

while IFS= read -r git_variable; do
  unset "$git_variable"
done < <(git rev-parse --local-env-vars)
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_OPTIONAL_LOCKS=0

mkdir -p "$PINNED_CONTROL/scripts/release" "$EVIDENCE"
cp "$CONTROL/scripts/release/"{common,verify-upstream-tag}.sh "$PINNED_CONTROL/scripts/release/"
cp "$CONTROL/release/upstream/v1.106.7/"{tag-object,nickoneill.pub} "$EVIDENCE/"
cat > "$FIXTURE/original.json" << JSON
{
  "upstream": {
    "repository": "tailscale/tailscale",
    "tag": "v1.106.7",
    "commit": "$COMMIT",
    "tag_object": "$TAG_OBJECT"
  }
}
JSON
cp "$FIXTURE/original.json" "$MANIFEST"

git init --quiet --initial-branch=main "$SOURCE"
git -C "$SOURCE" -c protocol.file.allow=always fetch --quiet --depth=1 --no-tags "$EXACT_SOURCE" "$COMMIT"
git -C "$SOURCE" switch --quiet --detach FETCH_HEAD
test -z "$(git -C "$SOURCE" status --porcelain)"
test -z "$(git -C "$SOURCE" tag --list)"

verify() {
  GIT_ALLOW_PROTOCOL='' GIT_NO_LAZY_FETCH=1 \
    bash "$PINNED_CONTROL/scripts/release/verify-upstream-tag.sh" --source-repo "$SOURCE" --manifest "$MANIFEST"
}

expect_failure() {
  local diagnostic="$1"
  if verify > "$FIXTURE/verify.log" 2>&1 || ! grep -Fq "$diagnostic" "$FIXTURE/verify.log"; then
    cat "$FIXTURE/verify.log" >&2
    printf 'FAIL: expected upstream verifier to report %s\n' "$diagnostic" >&2
    exit 1
  fi
}

snapshot_git() {
  (cd "$SOURCE" && find .git -type f -print0 | sort -z | xargs -0 sha256sum)
}

snapshot_git > "$FIXTURE/before"
verify > "$FIXTURE/verify.log"
grep -Fq 'Local tag: absent' "$FIXTURE/verify.log"
snapshot_git > "$FIXTURE/after"
cmp "$FIXTURE/before" "$FIXTURE/after"
test -z "$(git -C "$SOURCE" status --porcelain)"

git -C "$SOURCE" update-ref "$TAG_REF" "$(git -C "$SOURCE" hash-object -w -t tag "$EVIDENCE/tag-object")"
verify > "$FIXTURE/verify.log"
grep -Fq 'Local tag: matched' "$FIXTURE/verify.log"
git -C "$SOURCE" update-ref "$TAG_REF" "$COMMIT"
expect_failure 'local upstream tag differs'
git -C "$SOURCE" update-ref -d "$TAG_REF" "$COMMIT"

printf '%s\n' 'malformed-ref' > "$SOURCE/.git/$TAG_REF"
expect_failure 'could not determine whether the local upstream tag exists'
printf '%s\n' '0000000000000000000000000000000000000001' > "$SOURCE/.git/$TAG_REF"
expect_failure 'local upstream tag differs'
rm -- "$SOURCE/.git/$TAG_REF"

sed "s/$TAG_OBJECT/$COMMIT/" "$FIXTURE/original.json" > "$MANIFEST"
expect_failure 'manifest upstream tag object differs'
sed "s/$COMMIT/$TAG_OBJECT/" "$FIXTURE/original.json" > "$MANIFEST"
expect_failure 'manifest upstream commit differs'
sed 's/v1\.106\.7/v1.106.8/' "$FIXTURE/original.json" > "$MANIFEST"
expect_failure 'no pinned tag evidence'
sed 's/tailscale\/tailscale/fork\/tailscale/' "$FIXTURE/original.json" > "$MANIFEST"
expect_failure 'no pinned tag evidence'
sed '/"tag_object"/d; /"commit"/s/,$//' "$FIXTURE/original.json" > "$MANIFEST"
expect_failure 'manifest field is absent: upstream.tag_object'
cp "$FIXTURE/original.json" "$MANIFEST"

sed -i 's/Release 1.106.7/Altered release/' "$EVIDENCE/tag-object"
expect_failure 'pinned annotated tag object ID does not match'
cp "$CONTROL/release/upstream/v1.106.7/tag-object" "$EVIDENCE/tag-object"
sed -i 's/^U1NIU0lH/V1NIU0lH/' "$EVIDENCE/tag-object"
expect_failure 'pinned annotated tag object ID does not match'
cp "$CONTROL/release/upstream/v1.106.7/tag-object" "$EVIDENCE/tag-object"

sed -i 's/^\(ssh-ed25519 [A-Za-z0-9+/]\{60\}\)[A-Za-z0-9+/]/\1A/' "$EVIDENCE/nickoneill.pub"
expect_failure 'pinned upstream public key fingerprint does not match'
cp "$CONTROL/release/upstream/v1.106.7/nickoneill.pub" "$EVIDENCE/nickoneill.pub"
cat "$CONTROL/release/upstream/v1.106.7/nickoneill.pub" >> "$EVIDENCE/nickoneill.pub"
expect_failure 'pinned upstream public key must contain one Ed25519 key'
cp "$CONTROL/release/upstream/v1.106.7/nickoneill.pub" "$EVIDENCE/nickoneill.pub"

SOURCE="$FIXTURE/empty"
git init --quiet --initial-branch=main "$SOURCE"
expect_failure 'pinned upstream commit is unavailable locally'

echo 'PASS: exact upstream tag verification is read-only and rejects conflicting evidence.'
