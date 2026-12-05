#!/usr/bin/env bash

# golangci-lint version, configuration and analysis cache of a Go project,
# shared by check.sh (install and run) and cache-key.sh (cache key).

# Version used when the project does not pin one.
QG_GOLANGCI_LINT_DEFAULT_VERSION=2.12.2

# Prints the sha256 of golangci-lint-<version>-linux-amd64.tar.gz for the
# versions installed from the release archive. Other versions are installed
# with go install, verified by the Go checksum database.
qg_golangci_lint_archive_sha256() {
  case "$1" in
    2.12.2) printf '%s\n' 8df580d2670fed8fa984aac0507099af8df275e665215f5c7a2ae3943893a553 ;;
    *) return 1 ;;
  esac
}

# Prints the golangci-lint version pinned by the project in $1, without the
# leading v: the first line of .golangci-lint-version, the golangci-lint entry
# of .tool-versions, or the github.com/golangci/golangci-lint/v2 requirement of
# go.mod, in this order (the files golangci/golangci-lint-action reads). Prints
# the default version when there is none. A version file with an invalid
# version prints the diagnostic and returns 1; go.mod is only a hint, so a
# requirement that is not a v2 release is ignored.
qg_golangci_lint_version() {
  local dir=$1
  local file value

  if [[ -f "$dir/.golangci-lint-version" ]]; then
    file=.golangci-lint-version
    value=$(sed -n '/[^[:space:]]/{s/^[[:space:]]*//;s/[[:space:]]*$//;p;q;}' "$dir/$file")
  elif [[ -f "$dir/.tool-versions" ]] && grep -q '^golangci-lint[[:space:]]' "$dir/.tool-versions"; then
    file=.tool-versions
    value=$(sed -nE '/^golangci-lint[[:space:]]/{s/^golangci-lint[[:space:]]+([^[:space:]#]*).*/\1/p;q;}' "$dir/$file")
  else
    value=
    if [[ -f "$dir/go.mod" ]]; then
      value=$(sed -nE '/=>/d;/^[[:space:]]*\/\//d;/github\.com\/golangci\/golangci-lint\/v2[[:space:]]+v2\.[0-9]+\.[0-9]+([[:space:]]|$)/{s/.*github\.com\/golangci\/golangci-lint\/v2[[:space:]]+v(2\.[0-9]+\.[0-9]+).*/\1/p;q;}' "$dir/go.mod")
    fi
    printf '%s\n' "${value:-$QG_GOLANGCI_LINT_DEFAULT_VERSION}"
    return 0
  fi

  value=${value#v}
  if [[ ! "$value" =~ ^2\.[0-9]+(\.[0-9]+)?$ ]]; then
    printf "Invalid golangci-lint version '%s' in %s: expected a golangci-lint v2 release, such as %s.\n" \
      "$value" "$file" "$QG_GOLANGCI_LINT_DEFAULT_VERSION"
    return 1
  fi
  printf '%s\n' "$value"
}

# Prints the configuration files that decide the golangci-lint run of the
# project in $1: its .golangci.yml and .golangci.yaml, or the organization
# fallback in the action directory $2 when it has neither.
qg_golangci_lint_config_files() {
  local dir=$1
  local action_dir=$2
  local name found=false

  for name in .golangci.yml .golangci.yaml; do
    if [[ -f "$dir/$name" ]]; then
      printf '%s\n' "$dir/$name"
      found=true
    fi
  done
  if [[ "$found" != true ]]; then
    printf '%s\n' "$action_dir/.golangci.yml"
  fi
}

# Prints the analysis cache directory golangci-lint uses: GOLANGCI_LINT_CACHE,
# or golangci-lint under the user cache directory.
qg_golangci_lint_cache_dir() {
  if [[ -n "${GOLANGCI_LINT_CACHE:-}" ]]; then
    printf '%s\n' "$GOLANGCI_LINT_CACHE"
  elif [[ "$(uname -s)" == Darwin ]]; then
    printf '%s/Library/Caches/golangci-lint\n' "$HOME"
  elif [[ "${XDG_CACHE_HOME:-}" == /* ]]; then
    printf '%s/golangci-lint\n' "$XDG_CACHE_HOME"
  else
    printf '%s/.cache/golangci-lint\n' "$HOME"
  fi
}
