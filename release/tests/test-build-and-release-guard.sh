#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
workflow=${1:-"$script_dir/../../.github/workflows/build-and-release.yml"}
tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT

awk '
  /^      - name: Skip if no app changes since last release$/ { found = 1; next }
  !found { next }
  in_run {
    if (NF && $0 !~ /^          /) exit
    print substr($0, 11)
    next
  }
  NF && $0 !~ /^        / { exit }
  /^        run: \|$/ { in_run = 1; next }
' "$workflow" >"$tmp_dir/guard.sh"
if [[ ! -s "$tmp_dir/guard.sh" ]]; then
  printf 'FAIL: no guard run block found in %s\n' "$workflow" >&2
  exit 1
fi

git init -q -b main "$tmp_dir/repo"
cd "$tmp_dir/repo"
git config user.name Test
git config user.email test@example.invalid
mkdir -p app docs 'app [ui]'
printf 'app\n' >app/main.txt
printf 'docs\n' >docs/readme.txt
printf 'ui\n' >'app [ui]/main.txt'
git add app docs 'app [ui]'
git commit -qm initial
git tag v1.2.3

failures=0
fail() {
  printf 'FAIL: %s\n' "$1" >&2
  failures=$((failures + 1))
}

expect_skip() {
  local scenario=$1 ref=$2 has_tag=$3 last_tag=$4 context=$5 expected=$6 diagnostic=${7:-}
  local output="$tmp_dir/github-output" stderr
  : >"$output"
  if ! stderr=$(GITHUB_REF="$ref" GITHUB_OUTPUT="$output" HAS_TAG="$has_tag" \
    LAST_TAG="$last_tag" BUILD_CONTEXT="$context" LC_ALL=C \
    bash --noprofile --norc -e "$tmp_dir/guard.sh" 2>&1 >/dev/null); then
    fail "$scenario: guard exited with an error: $stderr"
  fi
  if [[ $diagnostic == git-error ]]; then
    [[ $stderr == fatal:* ]] || fail "$scenario: expected a Git diagnostic, got '$stderr'"
  else
    [[ -z $stderr ]] || fail "$scenario: unexpected stderr: $stderr"
  fi
  [[ $(<"$output") == "skip=$expected" ]] ||
    fail "$scenario: expected skip=$expected in GITHUB_OUTPUT, got '$(<"$output")'"
}

for branch in main master; do
  expect_skip "$branch, unchanged context" "refs/heads/$branch" true v1.2.3 app true
  expect_skip "$branch, first release" "refs/heads/$branch" false '' app false
done
for ref in refs/heads/feature refs/heads/feature/main refs/tags/master refs/pull/42/merge; do
  expect_skip "$ref, unchanged context" "$ref" true v1.2.3 app false
done

printf 'more docs\n' >>docs/readme.txt
git commit -qam 'change docs'
for branch in main master; do
  expect_skip "$branch, only outside the context changed" "refs/heads/$branch" true v1.2.3 app true
  expect_skip "$branch, context changed" "refs/heads/$branch" true v1.2.3 docs false
done
expect_skip 'repository-root context changed' refs/heads/main true v1.2.3 . false

printf 'changed ui\n' >>'app [ui]/main.txt'
git commit -qam 'change ui'
expect_skip 'literal context path with spaces and brackets changed' refs/heads/main true v1.2.3 'app [ui]' false
expect_skip 'tag cannot be resolved' refs/heads/master true v0.0.0-missing app false git-error

if ((failures > 0)); then
  printf '%d failure(s)\n' "$failures" >&2
  exit 1
fi
printf 'build-and-release guard tests passed\n'
