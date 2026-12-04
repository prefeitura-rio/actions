#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
QUALITY_GATE_ROOT=$(cd -- "$SCRIPT_DIR/../.." && pwd)
# shellcheck disable=SC1091
source "$QUALITY_GATE_ROOT/scripts/lib/diagnostics.sh"
# shellcheck disable=SC1091
source "$QUALITY_GATE_ROOT/scripts/lib/tools.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/golangci-lint.sh"

CHECK=
PROJECT_DIR=.
ACTION_DIR="$SCRIPT_DIR/.."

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
    *)
      qg_error "Unknown argument: $1"
      exit 2
      ;;
  esac
done

PROJECT_DIR=$(cd -- "$PROJECT_DIR" && pwd)
ACTION_DIR=$(cd -- "$ACTION_DIR" && pwd)
qg_tool_cache_init
cd "$PROJECT_DIR"

GOLANGCI_LINT_VERSION=

install_format_tools() {
  local output="$QUALITY_GATE_TOOL_DOWNLOADS/gofumpt"
  local install_output

  if ! install_output=$(qg_download_verified \
    "https://github.com/mvdan/gofumpt/releases/download/v0.8.0/gofumpt_v0.8.0_linux_amd64" \
    "$output" \
    "11604bbaf7321abcc2fca2c6a37b7e9198bb1e76e5a86f297c07201e8ab1fda9" \
    gofumpt 2>&1); then
    qg_format_error \
      "gofumpt could not be installed." \
      "Retry the quality gate after verifying network access." \
      "$install_output"
    return 1
  fi
  if ! install_output=$(install -m 0755 "$output" "$QUALITY_GATE_TOOL_BIN/gofumpt" 2>&1); then
    qg_format_error \
      "gofumpt could not be installed." \
      "Retry the quality gate after verifying the tool cache." \
      "$install_output"
    return 1
  fi
  # setup-go exports GOTOOLCHAIN=local; goimports may require a newer Go than
  # the project, which go install downloads with GOTOOLCHAIN=auto.
  if ! install_output=$(GOTOOLCHAIN=auto GOBIN="$QUALITY_GATE_TOOL_BIN" go install golang.org/x/tools/cmd/goimports@v0.35.0 2>&1); then
    qg_format_error \
      "goimports could not be installed." \
      "Run GOBIN=\"$QUALITY_GATE_TOOL_BIN\" go install golang.org/x/tools/cmd/goimports@v0.35.0 locally." \
      "$install_output"
    return 1
  fi
}

# Succeeds when $1 is a golangci-lint binary of version $2.
golangci_lint_has_version() {
  local target=$1
  local version_pattern="(^|[[:space:]])v?${2//./\\.}([[:space:]]|$)"
  local version_output

  [[ -x "$target" ]] || return 1
  version_output=$("$target" version 2>&1) || return 1
  [[ "$version_output" =~ $version_pattern ]]
}

install_lint_release() {
  local checksum=$1
  local name="golangci-lint-${GOLANGCI_LINT_VERSION}-linux-amd64"
  local archive="$QUALITY_GATE_TOOL_DOWNLOADS/$name.tar.gz"
  local target="$QUALITY_GATE_TOOL_BIN/golangci-lint"
  local install_output

  if ! install_output=$(qg_download_verified \
    "https://github.com/golangci/golangci-lint/releases/download/v${GOLANGCI_LINT_VERSION}/$name.tar.gz" \
    "$archive" \
    "$checksum" \
    golangci-lint 2>&1); then
    qg_tool_error golangci-lint-install "$(printf 'golangci-lint %s could not be installed.\n%s\nhint: Retry the quality gate after verifying network access.' \
      "$GOLANGCI_LINT_VERSION" "$install_output")"
    return 1
  fi
  if ! install_output=$({ tar -xzOf "$archive" "$name/golangci-lint" > "$target.tmp" &&
    chmod 0755 "$target.tmp" &&
    mv -f "$target.tmp" "$target"; } 2>&1); then
    rm -f "$target.tmp"
    qg_tool_error golangci-lint-install "$(printf 'golangci-lint %s could not be extracted.\n%s' \
      "$GOLANGCI_LINT_VERSION" "$install_output")"
    return 1
  fi
}

install_lint_from_source() {
  local install_output

  # setup-go exports GOTOOLCHAIN=local; golangci-lint may require a newer Go
  # than the project, which go install downloads with GOTOOLCHAIN=auto.
  if ! install_output=$(GOTOOLCHAIN=auto GOBIN="$QUALITY_GATE_TOOL_BIN" go install "github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v$GOLANGCI_LINT_VERSION" 2>&1); then
    qg_tool_error golangci-lint-install "$install_output"
    return 1
  fi
}

# Runs golangci-lint with the project configuration, or with the organization
# fallback when the project has no .golangci.yml or .golangci.yaml.
golangci_lint_with_config() {
  if [[ -f .golangci.yml || -f .golangci.yaml ]]; then
    golangci-lint "$@"
  else
    golangci-lint "$@" --config "$ACTION_DIR/.golangci.yml"
  fi
}

# Fails when golangci-lint refuses the Go version the project targets (the
# toolchain or go directive of go.mod, or run.go): a release binary is built
# with one Go version and does not lint code for a newer one.
lint_tool_supports_project() {
  local output

  if output=$(golangci_lint_with_config config path 2>&1); then
    return 0
  fi
  [[ "$output" != *"used to build golangci-lint is lower than the targeted Go version"* ]]
}

# Installs the golangci-lint version the project pins (default
# QG_GOLANGCI_LINT_DEFAULT_VERSION): the release binary, verified by sha256,
# when the version has a pinned checksum and the runner is Linux x86_64;
# otherwise, or when the binary does not support the Go version of the
# project, go install.
install_lint_tool() {
  local target="$QUALITY_GATE_TOOL_BIN/golangci-lint"
  local version checksum

  if ! version=$(qg_golangci_lint_version "$PROJECT_DIR"); then
    qg_tool_error golangci-lint-install "$version"
    return 1
  fi
  GOLANGCI_LINT_VERSION=$version

  if golangci_lint_has_version "$target" "$GOLANGCI_LINT_VERSION"; then
    echo "golangci-lint $GOLANGCI_LINT_VERSION: found in the tool cache."
  elif [[ "$(uname -s)-$(uname -m)" == Linux-x86_64 ]] && checksum=$(qg_golangci_lint_archive_sha256 "$GOLANGCI_LINT_VERSION"); then
    install_lint_release "$checksum" || return 1
    echo "golangci-lint $GOLANGCI_LINT_VERSION: release binary, sha256 verified."
  else
    echo "golangci-lint $GOLANGCI_LINT_VERSION: no pinned release binary for this version or platform, installing it with go install."
    install_lint_from_source
    return
  fi

  if ! lint_tool_supports_project; then
    echo "golangci-lint $GOLANGCI_LINT_VERSION: this binary does not support the Go version of the project, installing it with go install."
    install_lint_from_source
  fi
}

format_gofumpt() {
  local unformatted diff_output diff_status=0
  unformatted=$(gofumpt -l .)
  if [[ -n "$unformatted" ]]; then
    diff_output=$(gofumpt -d . 2>&1) || diff_status=$?
    if [[ "$diff_status" -ne 0 && "$diff_status" -ne 1 ]] || [[ -z "$diff_output" ]]; then
      qg_format_error \
        "gofumpt could not complete the formatting check." \
        "gofumpt -w ." \
        "$diff_output"
      return 1
    fi
    printf '%s\n' "$diff_output" >&2
    qg_format_error "$(cat <<EOF
gofumpt found unformatted files.

Files requiring formatting:
$(printf '%s\n' "$unformatted" | while IFS= read -r file; do printf -- '- %s\n' "$file"; done)
EOF
)" "gofumpt -w ."
    return 1
  fi
  echo "gofumpt: all files are correctly formatted."
}

format_goimports() {
  local unformatted diff_output diff_status=0
  unformatted=$(goimports -l .)
  if [[ -n "$unformatted" ]]; then
    diff_output=$(goimports -d . 2>&1) || diff_status=$?
    if [[ "$diff_status" -ne 0 && "$diff_status" -ne 1 ]] || [[ -z "$diff_output" ]]; then
      qg_format_error \
        "goimports could not complete the import organisation check." \
        "goimports -w ." \
        "$diff_output"
      return 1
    fi
    printf '%s\n' "$diff_output" >&2
    qg_format_error "$(cat <<EOF
goimports found files with unorganised imports.

Files requiring import organisation:
$(printf '%s\n' "$unformatted" | while IFS= read -r file; do printf -- '- %s\n' "$file"; done)
EOF
)" "goimports -w ."
    return 1
  fi
  echo "goimports: all import blocks are correctly organised."
}

run_strlint() {
  local tmp_config
  tmp_config=$(mktemp "${TMPDIR:-/tmp}/quality-gate.XXXXXX.yaml")
  local cleanup
  printf -v cleanup 'rm -f -- %q' "$tmp_config"
  # shellcheck disable=SC2064
  trap "$cleanup" EXIT
  printf 'ruleDirs:\n  - %s/rules\n' "$ACTION_DIR" > "$tmp_config"
  ast-grep scan --config "$tmp_config"
  rm -f "$tmp_config"
  trap - EXIT
  echo "Org-wide ast-grep rules passed."

  if qg_root_ast_grep_rules_selected; then
    ast-grep scan
    echo "Repo-local ast-grep rules passed."
  elif [[ -f .quality-gate/sgconfig.yaml ]]; then
    ast-grep scan --config .quality-gate/sgconfig.yaml
    echo "Repo-local ast-grep rules passed."
  elif [[ -d .quality-gate/rules ]]; then
    local repo_config
    repo_config=$(mktemp "${TMPDIR:-/tmp}/quality-gate-local.XXXXXX.yaml")
    printf 'ruleDirs:\n  - .quality-gate/rules\n' > "$repo_config"
    ast-grep scan --config "$repo_config"
    rm -f "$repo_config"
    echo "Repo-local ast-grep rules passed."
  else
    echo "No repo-local ast-grep rules found - skipping."
  fi
}

case "$CHECK" in
  app:format)
    install_format_tools
    format_gofumpt
    format_goimports
    ;;
  app:lint)
    install_lint_tool
    qg_run_tool golangci-lint golangci_lint_with_config run
    ;;
  app:strlint)
    qg_install_ast_grep
    run_strlint
    ;;
  app:typecheck)
    qg_run_typecheck go go vet ./...
    if [[ -d cmd ]]; then
      qg_run_typecheck \
        go \
        go build -ldflags='-s -w' -o /dev/null ./cmd/...
    else
      qg_run_typecheck \
        go \
        go build -ldflags='-s -w' -o /dev/null ./...
    fi
    ;;
  app:test)
    CGO_ENABLED=1 go test -count=1 -race -v ./...
    ;;
  *)
    qg_error "Unknown check: $CHECK"
    exit 2
    ;;
esac
