#!/usr/bin/env bash
set -euo pipefail

# Prints the Go caches of a check as key=value records, one per line:
#   key=<primary key>
#   restore-key=<key prefix>   (most specific first)
#   path=<directory>
# Each check has its own caches: the module cache and the build cache, and
# for app:lint also the golangci-lint analysis cache. The key changes with the
# check, the platform, the project, the Go version, the golangci-lint version
# and configuration, go.mod and go.sum, and every week, so that the caches are
# refreshed. Prints nothing for app:strlint, which does not use Go.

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

paths=()
for dir in "$mod_cache" "$build_cache"; do
  if [[ "$dir" == /* ]]; then
    paths+=("$dir")
  fi
done

prefix="quality-gate-go-${CHECK#app:}-$(uname -s)-$(uname -m)-$scope"
versions=$go_version
fingerprint_input=

if [[ "$CHECK" == app:lint ]]; then
  # An invalid pinned version fails the check itself, with its diagnostic.
  lint_version=$(qg_golangci_lint_version "$PROJECT_DIR") || exit 0
  versions+="-golangci-lint-$lint_version"
  while IFS= read -r config; do
    fingerprint_input+=$(printf 'config %s\n' "$(sha256sum < "$config")")$'\n'
  done < <(qg_golangci_lint_config_files "$PROJECT_DIR" "$ACTION_DIR")
  paths+=("$(qg_golangci_lint_cache_dir)")
fi

for file in go.mod go.sum; do
  if [[ -f "$file" ]]; then
    fingerprint_input+=$(printf '%s %s\n' "$file" "$(sha256sum < "$file")")$'\n'
  fi
done

if [[ ${#paths[@]} -eq 0 ]]; then
  exit 0
fi

fingerprint=$(printf '%s' "$fingerprint_input" | sha256sum)
fingerprint=${fingerprint:0:16}
period=$(date -u +%G-W%V)

printf 'key=%s-%s-%s-%s\n' "$prefix" "$versions" "$fingerprint" "$period"
printf 'restore-key=%s-%s-%s-\n' "$prefix" "$versions" "$fingerprint"
printf 'restore-key=%s-%s-\n' "$prefix" "$versions"
printf 'restore-key=%s-\n' "$prefix"
printf 'path=%s\n' "${paths[@]}"
