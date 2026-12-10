#!/usr/bin/env bash
# Tests the "Release version" step of .github/workflows/docker-publish.yml in throwaway git repos:
# release tags must be vX.Y.Z, sit on the release branch and match package.json / pubspec.yaml.
#   examples/release-test/run-tests.sh   (needs git, python3 with PyYAML)
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

python3 - "$repo/.github/workflows/docker-publish.yml" "$work/step.sh" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
step = next(s for s in wf["jobs"]["build"]["steps"] if s.get("id") == "release")
open(sys.argv[2], "w").write(step["run"])
PY

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

# A repo with history on main and a separate feature branch, like actions/checkout with fetch-depth 0
origin="$work/origin.git"
git init -q --bare -b main "$origin"
src="$work/src"
git init -q -b main "$src"
git -C "$src" config user.email t@t && git -C "$src" config user.name t
mkdir -p "$src/backend" "$src/frontend"
echo '{"name":"api","version":"1.2.0"}' >"$src/backend/package.json"
printf 'name: web\nversion: 1.2.0+7\n' >"$src/frontend/pubspec.yaml"
git -C "$src" add -A && git -C "$src" commit -qm release
main_sha="$(git -C "$src" rev-parse HEAD)"
git -C "$src" checkout -qb feature
echo x >"$src/x" && git -C "$src" add x && git -C "$src" commit -qm feature
feature_sha="$(git -C "$src" rev-parse HEAD)"
git -C "$src" remote add origin "$origin" && git -C "$src" -c push.negotiate=false push -q origin main feature
ws="$work/ws"
git clone -q "$origin" "$ws"

# run <ref-type> <ref-name> <sha> <context>: runs the step, prints its outputs, returns its status
run() {
  local out="$work/out"
  : >"$out"
  (cd "$ws" && GITHUB_OUTPUT="$out" GITHUB_REF_TYPE="$1" GITHUB_REF_NAME="$2" GITHUB_SHA="$3" \
    CONTEXT="$4" RELEASE_BRANCH=main bash -e "$work/step.sh") >"$work/log" 2>&1 || return 1
  tr '\n' ' ' <"$out"
}

out="$(run branch dev "$main_sha" backend)" || fail "branch build failed: $(cat "$work/log")"
[[ "$out" == "version= image-tag=$main_sha " ]] || fail "branch build outputs: $out"
pass "branch builds are tagged with the commit SHA only"

out="$(run tag v1.2.0 "$main_sha" backend)" || fail "valid release failed: $(cat "$work/log")"
[[ "$out" == "version=1.2.0 image-tag=1.2.0 " ]] || fail "release outputs: $out"
out="$(run tag v1.2.0 "$main_sha" frontend)" || fail "pubspec +build release failed: $(cat "$work/log")"
[[ "$out" == "version=1.2.0 image-tag=1.2.0 " ]] || fail "pubspec release outputs: $out"
out="$(run tag v1.2.0 "$main_sha" .)" || fail "release without version file failed: $(cat "$work/log")"
pass "v1.2.0 on main matching package.json / pubspec.yaml (1.2.0+7) -> image tag 1.2.0"

for bad in v1.2 1.2.0 v1.2.0-rc1 v01.2.0 v1.2.0.1; do
  if run tag "$bad" "$main_sha" backend >/dev/null; then fail "accepted tag $bad"; fi
done
pass "rejects tags that are not plain vMAJOR.MINOR.PATCH"

if run tag v1.3.0 "$main_sha" backend >/dev/null; then fail "accepted version mismatch"; fi
grep -q "does not match version '1.2.0'" "$work/log" || fail "unclear mismatch message: $(cat "$work/log")"
if run tag v1.3.0 "$main_sha" frontend >/dev/null; then fail "accepted pubspec mismatch"; fi
pass "rejects a tag that does not match package.json / pubspec.yaml"

if run tag v1.2.0 "$feature_sha" backend >/dev/null; then fail "accepted tag outside main"; fi
grep -q "not on 'main'" "$work/log" || fail "unclear branch message: $(cat "$work/log")"
pass "rejects a release tag on a commit that is not on main"

echo "all release tests passed"
