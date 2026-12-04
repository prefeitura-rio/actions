#!/usr/bin/env bash
set -euo pipefail

# Prints the Go caches of a check as key=value records, one per line. The
# cache the check restores and saves:
#   key=<primary key>
#   restore-key=<key prefix>   (most specific first)
#   path=<directory>
# and, for app:lint, the cache it only restores, with extra-key=,
# extra-restore-key= and extra-path= records.
# app:typecheck caches the module cache and the build cache (the build
# cache entry); app:lint the golangci-lint analysis cache, and it restores the
# build cache entry of app:typecheck for the modules and the export data of
# the packages; app:format and app:test their own module and build caches.
# A key changes with the cache, the platform, the project, the Go version,
# the golangci-lint version and configuration, go.mod and go.sum, and every
# week, so that the caches are refreshed. Prints nothing for app:strlint,
# which does not use Go.

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/golangci-lint.sh"

CHECK=
PROJECT_DIR=.
ACTION_DIR="$SCRIPT_DIR/.."
SCOPE=

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check)
      CHECK=${2:?missing value for --check}
      shift 2
      ;;
    --working-directory)
      PROJECT_DIR=${2:?missing value for --working-directory}
      shift 2
      ;;
    --action-directory)
      ACTION_DIR=${2:?missing value for --action-directory}
      shift 2
      ;;
    --scope)
      SCOPE=${2?missing value for --scope}
      shift 2
      ;;
    *)
      printf 'Unknown argument: %s\n' "$1" >&2
      exit 2
      ;;
  esac
done

case "$CHECK" in
  app:format | app:lint | app:typecheck | app:test) ;;
  *) exit 0 ;;
esac

PROJECT_DIR=$(cd -- "$PROJECT_DIR" && pwd)
ACTION_DIR=$(cd -- "$ACTION_DIR" && pwd)
cd "$PROJECT_DIR"

# The project as the caller names it (the working directory), so that the
# projects of a repository do not restore each other's caches.
scope=${SCOPE:-$(basename -- "$PROJECT_DIR")}
scope=${scope#./}
while [[ "$scope" == */ ]]; do
  scope=${scope%/}
done
if [[ -z "$scope" || "$scope" == . ]]; then
  scope=root
fi
scope=${scope//[^A-Za-z0-9._-]/_}

go_env=$(go env GOVERSION GOMODCACHE GOCACHE)
{
  IFS= read -r go_version
  IFS= read -r mod_cache
  IFS= read -r build_cache
} <<< "$go_env"

go_paths=()
for dir in "$mod_cache" "$build_cache"; do
  if [[ "$dir" == /* ]]; then
    go_paths+=("$dir")
  fi
done

platform="$(uname -s)-$(uname -m)"
period=$(date -u +%G-W%V)
deps=
for file in go.mod go.sum; do
  if [[ -f "$file" ]]; then
    deps+=$(printf '%s %s\n' "$file" "$(sha256sum < "$file")")$'\n'
  fi
done

# print_entry <record prefix> <cache name> <versions> <fingerprint input> <directory>...
print_entry() {
  local record=$1
  local name=$2
  local versions=$3
  local fingerprint
  local prefix="quality-gate-go-$name-$platform-$scope"
  local dir

  fingerprint=$(printf '%s' "$4" | sha256sum)
  fingerprint=${fingerprint:0:16}
  shift 4
  if [[ $# -eq 0 ]]; then
    return 0
  fi
  printf '%skey=%s-%s-%s-%s\n' "$record" "$prefix" "$versions" "$fingerprint" "$period"
  printf '%srestore-key=%s-%s-%s-\n' "$record" "$prefix" "$versions" "$fingerprint"
  printf '%srestore-key=%s-%s-\n' "$record" "$prefix" "$versions"
  printf '%srestore-key=%s-\n' "$record" "$prefix"
  for dir in "$@"; do
    printf '%spath=%s\n' "$record" "$dir"
  done
}

case "$CHECK" in
  app:typecheck)
    print_entry "" build "$go_version" "$deps" "${go_paths[@]}"
    ;;
  app:lint)
    # An invalid pinned version fails the check itself, with its diagnostic.
    lint_version=$(qg_golangci_lint_version "$PROJECT_DIR") || exit 0
    configs=
    while IFS= read -r config; do
      configs+=$(printf 'config %s\n' "$(sha256sum < "$config")")$'\n'
    done < <(qg_golangci_lint_config_files "$PROJECT_DIR" "$ACTION_DIR")
    print_entry "" lint "$go_version-golangci-lint-$lint_version" "$configs$deps" "$(qg_golangci_lint_cache_dir)"
    print_entry extra- build "$go_version" "$deps" "${go_paths[@]}"
    ;;
  app:format | app:test)
    print_entry "" "${CHECK#app:}" "$go_version" "$deps" "${go_paths[@]}"
    ;;
esac
