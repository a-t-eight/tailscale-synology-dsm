#!/usr/bin/env bash
set -euo pipefail

CONTROL="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
FIXTURE="$(mktemp -d)"
trap 'rm -rf -- "$FIXTURE"' EXIT
SOURCE="$FIXTURE/source"
TARGET="$FIXTURE/work"
FIXTURE_CONTROL="$FIXTURE/control"
CANDIDATE="$FIXTURE_CONTROL/inputs.yaml"

while IFS= read -r git_variable; do
  unset "$git_variable"
done < <(git rev-parse --local-env-vars)
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
git init --quiet --initial-branch=main "$SOURCE"
git init --quiet --bare --initial-branch=main "$FIXTURE/origin.git"
git -C "$SOURCE" remote add origin "$FIXTURE/origin.git"
git -C "$SOURCE" config user.name 'Fixture Author'
git -C "$SOURCE" config user.email fixture@example.invalid
git -C "$SOURCE" commit --quiet --allow-empty -m 'Common upstream'
common_upstream="$(git -C "$SOURCE" rev-parse HEAD)"
git -C "$SOURCE" commit --quiet --allow-empty -m 'Previous upstream'
old_upstream="$(git -C "$SOURCE" rev-parse HEAD)"
git -C "$SOURCE" switch --quiet --detach "$common_upstream"
git -C "$SOURCE" commit --quiet --allow-empty -m 'New upstream'
new_upstream="$(git -C "$SOURCE" rev-parse HEAD)"
git -C "$SOURCE" tag -a v1.106.7 -m "Synthetic tag"
tag_object="$(git -C "$SOURCE" rev-parse refs/tags/v1.106.7)"
git -C "$SOURCE" switch --quiet --detach "$old_upstream"
git -C "$SOURCE" commit --quiet --allow-empty -m 'Accepted source'
old_source="$(git -C "$SOURCE" rev-parse HEAD)"
old_tree="$(git -C "$SOURCE" rev-parse 'HEAD^{tree}')"

mkdir -p "$FIXTURE_CONTROL/scripts/release" "$FIXTURE_CONTROL/release"
git init --quiet --initial-branch=synology/main "$FIXTURE_CONTROL"
cp "$CONTROL/scripts/release/"{common,prepare-version,pre-commit-work}.sh "$FIXTURE_CONTROL/scripts/release/"
cp "$CONTROL/scripts/setup-worktree.sh" "$FIXTURE_CONTROL/scripts/"
cp -R "$CONTROL/.githooks" "$FIXTURE_CONTROL/"
cat > "$FIXTURE_CONTROL/scripts/release/verify-upstream-tag.sh" << 'SYNTHETIC_VERIFIER'
#!/usr/bin/env bash
set -euo pipefail
test "$1" = --source-repo && test "$3" = --manifest
root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$root/common.sh"
if [ "$(release_manifest_get "$4" upstream.tag_object)" != "$(cat "$root/tag-object")" ]; then
  echo "FAIL: synthetic upstream trust does not match" >&2
  exit 1
fi
SYNTHETIC_VERIFIER
printf '%s\n' "$tag_object" > "$FIXTURE_CONTROL/scripts/release/tag-object"
python3 - "$CONTROL" "$FIXTURE_CONTROL" "$old_upstream" "$old_source" "$old_tree" "$new_upstream" "$tag_object" << 'PY'
import json
import sys
from pathlib import Path

control, fixture = map(Path, sys.argv[1:3])
old_upstream, old_source, old_tree, new_upstream, tag_object = sys.argv[3:]
manifest = json.loads((control / "release/manifest.yaml").read_text())
candidate = json.loads((control / "release/candidates/v1.106.7-r1.yaml").read_text())
manifest["upstream"]["commit"] = old_upstream
manifest["downstream"].update(release_commit=old_source, release_tree=old_tree)
candidate["baseline"].update(
    upstream_commit=old_upstream, release_commit=old_source, release_tree=old_tree
)
candidate["upstream"].update(commit=new_upstream, tag_object=tag_object)
candidate["package"] = {
    "version": "1.106.7",
    "architecture": "x86_64",
    "build_number": "700106163",
    "package_center_build_number": "720106163",
}
(fixture / "release/manifest.yaml").write_text(json.dumps(manifest))
(fixture / "inputs.yaml").write_text(json.dumps(candidate))
PY

prepare() {
  bash "$FIXTURE_CONTROL/scripts/release/prepare-version.sh" \
    --source-repo "$SOURCE" \
    --candidate-manifest "$CANDIDATE" \
    --target-worktree "$TARGET" \
    "$@"
}

expect_failure() {
  if "$@" > "$FIXTURE/failed.log" 2>&1; then
    printf 'FAIL: expected command to fail: %s\n' "$1" >&2
    exit 1
  fi
}

test -f "$CONTROL/release/candidates/v1.106.7-r1.yaml"
prepare
test ! -e "$TARGET"
cp "$CANDIDATE" "$FIXTURE/verified-input.yaml"
sed -i "s/$tag_object/$old_upstream/" "$CANDIDATE"
expect_failure prepare --confirm-create
grep -q 'synthetic upstream trust does not match' "$FIXTURE/failed.log"
test ! -e "$TARGET"
cp "$FIXTURE/verified-input.yaml" "$CANDIDATE"
expect_failure git -C "$SOURCE" show-ref --verify refs/heads/work/v1.106.7-r1-synology
git -C "$SOURCE" tag --force v1.106.7 "$old_upstream" > /dev/null
expect_failure prepare --confirm-create
grep -q 'local upstream tag does not match' "$FIXTURE/failed.log"
test ! -e "$TARGET"

git -C "$SOURCE" switch --quiet --orphan unrelated
git -C "$SOURCE" commit --quiet --allow-empty -m 'Unrelated upstream'
unrelated="$(git -C "$SOURCE" rev-parse HEAD)"
git -C "$SOURCE" tag --force v1.106.7 "$unrelated" > /dev/null
git -C "$SOURCE" switch --quiet --detach "$old_source"
sed -i "s/$new_upstream/$unrelated/" "$CANDIDATE"
expect_failure prepare --confirm-create
grep -q 'does not contain the expected accepted baseline and ancestry' "$FIXTURE/failed.log"
test ! -e "$TARGET"
sed -i "s/$unrelated/$new_upstream/" "$CANDIDATE"
git -C "$SOURCE" tag --force v1.106.7 "$new_upstream" > /dev/null

prepare --confirm-create
test "$(git -C "$TARGET" rev-parse HEAD)" = "$new_upstream"
test "$(git -C "$TARGET" config --worktree --bool --get commit.gpgsign)" = true
hooks="$(git -C "$TARGET" config --worktree --get core.hooksPath)"

printf '#!/usr/bin/env bash\nif\n' > "$TARGET/test.sh"
git -C "$TARGET" add -- test.sh
printf '#!/usr/bin/env bash\ntrue\n' > "$TARGET/test.sh"
expect_failure bash -c 'cd "$1" && "$2/pre-commit"' _ "$TARGET" "$hooks"
grep -q 'invalid staged shell script: test.sh' "$FIXTURE/failed.log"

git -C "$TARGET" add -- test.sh
printf '#!/usr/bin/env bash\nif\n' > "$TARGET/test.sh"
(cd "$TARGET" && "$hooks/pre-commit")
expect_failure prepare --confirm-create

echo 'PASS: version preparation pins the worktree and checks staged shell content.'
