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
mkdir -p app docs docker 'app [ui]' no-dockerfile linked-ignore-context
for dockerfile in Dockerfile app/Dockerfile docs/Dockerfile 'app [ui]/Dockerfile' \
  docker/{app,alias-ignore}.Dockerfile linked-ignore-context/Dockerfile; do
  printf 'FROM scratch\n' >"$dockerfile"
done
printf 'notes.txt\n' >docker/app.Dockerfile.dockerignore
ln -s app.Dockerfile docker/linked.Dockerfile
ln -s app linked-context
ln -s ../docker/app.Dockerfile.dockerignore linked-ignore-context/.dockerignore
ln -s app.Dockerfile.dockerignore docker/alias-ignore.Dockerfile.dockerignore
printf 'app\n' >app/main.txt
printf 'docs\n' >docs/readme.txt
printf 'ui\n' >'app [ui]/main.txt'
printf 'context without Dockerfile\n' >no-dockerfile/README
git add .
git commit -qm initial
git tag v1.2.3

failures=0
fail() {
  printf 'FAIL: %s\n' "$1" >&2
  failures=$((failures + 1))
}

expect_skip() {
  local scenario=$1 ref=$2 has_tag=$3 last_tag=$4 context=$5 expected=$6
  local dockerfile=${7:-} diagnostic=${8:-}
  local output="$tmp_dir/github-output" stderr
  : >"$output"
  if ! stderr=$(GITHUB_REF="$ref" GITHUB_OUTPUT="$output" HAS_TAG="$has_tag" \
    LAST_TAG="$last_tag" BUILD_CONTEXT="$context" BUILD_DOCKERFILE="$dockerfile" LC_ALL=C \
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
  expect_skip "$branch, unchanged explicit Dockerfile outside context" "refs/heads/$branch" true v1.2.3 app true docker/app.Dockerfile
  expect_skip "$branch, first release" "refs/heads/$branch" false '' app false
done
for ref in refs/heads/feature refs/heads/feature/main refs/tags/master refs/pull/42/merge; do
  expect_skip "$ref, unchanged context" "$ref" true v1.2.3 app false
done
expect_skip 'missing context directory' refs/heads/main true v1.2.3 missing false
expect_skip 'file instead of context directory' refs/heads/main true v1.2.3 app/main.txt false
expect_skip 'missing default Dockerfile' refs/heads/main true v1.2.3 no-dockerfile false
expect_skip 'missing explicit Dockerfile' refs/heads/main true v1.2.3 app false docker/missing.Dockerfile
expect_skip 'Dockerfile is a symbolic link' refs/heads/main true v1.2.3 app false docker/linked.Dockerfile
expect_skip 'context is a symbolic link' refs/heads/main true v1.2.3 linked-context false docker/app.Dockerfile
expect_skip 'context .dockerignore is a symbolic link' refs/heads/main true v1.2.3 linked-ignore-context false
expect_skip 'Dockerfile-specific ignore file is a symbolic link' refs/heads/main true v1.2.3 app false docker/alias-ignore.Dockerfile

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
expect_skip 'tag cannot be resolved' refs/heads/master true v0.0.0-missing app false '' git-error

git tag v1.2.4
printf 'LABEL version=2\n' >>docker/app.Dockerfile
git commit -qam 'change only the explicit Dockerfile'
for branch in main master; do
  expect_skip "$branch, only the explicit Dockerfile changed" "refs/heads/$branch" true v1.2.4 app false docker/app.Dockerfile
done

git tag v1.2.5
printf 'main.txt\n' >>docker/app.Dockerfile.dockerignore
git commit -qam 'change only the Dockerfile-specific ignore file'
for branch in main master; do
  expect_skip "$branch, only the Dockerfile-specific ignore file changed" "refs/heads/$branch" true v1.2.5 app false docker/app.Dockerfile
done

if ((failures > 0)); then
  printf '%d failure(s)\n' "$failures" >&2
  exit 1
fi
printf 'build-and-release guard tests passed\n'
