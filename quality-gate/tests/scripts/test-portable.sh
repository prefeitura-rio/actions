#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
FIXTURES="$ROOT/fixtures"
ERROR_FILE=$(mktemp)
SUCCESS_FILE=$(mktemp)
SUMMARY_NAME_FILE=$(mktemp)
SUMMARY_FILE=$(mktemp)
TEMP_DIR=$(mktemp -d)
trap 'rm -rf "$ERROR_FILE" "$SUCCESS_FILE" "$SUMMARY_NAME_FILE" "$SUMMARY_FILE" "$TEMP_DIR"' EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

assert_equal() {
  local expected=$1
  local actual=$2
  local message=$3
  [[ "$actual" == "$expected" ]] || fail "$message: expected '$expected', got '$actual'"
}

assert_contains() {
  local value=$1
  local expected=$2
  local message=$3
  [[ "$value" == *"$expected"* ]] || fail "$message: missing '$expected'"
}

unset GITHUB_ACTION_PATH GITHUB_ENV GITHUB_OUTPUT GITHUB_PATH GITHUB_STEP_SUMMARY RUNNER_TEMP RUNNER_TOOL_CACHE
# shellcheck disable=SC1091
source "$ROOT/scripts/lib/diagnostics.sh"

assert_equal \
  "name=go" \
  "$(bash "$ROOT/scripts/detect-languages.sh" --check app:format --working-directory "$FIXTURES/../go/fixtures/pass")" \
  "single-language detection"

assert_equal \
  'languages=["go","python","typescript"]' \
  "$(bash "$ROOT/scripts/detect-languages.sh" --check detect-only --working-directory "$FIXTURES/error/multiple-languages")" \
  "multi-language detection"

if QUALITY_GATE_ERROR_FILE="$ERROR_FILE" bash "$ROOT/scripts/detect-languages.sh" --check app:format --working-directory "$FIXTURES/error/multiple-languages"; then
  fail "multiple languages without override should be rejected for normal check"
fi
assert_equal \
  "Multiple supported languages detected: go python typescript. Run quality-gate once per language, or use the detect-only check to enumerate languages." \
  "$(<"$ERROR_FILE")" \
  "multi-language normal check rejection diagnostic"

assert_equal \
  "name=go" \
  "$(bash "$ROOT/scripts/detect-languages.sh" --check app:format --language go --working-directory "$FIXTURES/../go/fixtures/pass")" \
  "matching language override"

if QUALITY_GATE_ERROR_FILE="$ERROR_FILE" bash "$ROOT/scripts/detect-languages.sh" --check app:format --language python --working-directory "$FIXTURES/../go/fixtures/pass"; then
  fail "mismatched language override should be rejected"
fi
assert_equal \
  "Requested language 'python' not detected in project. Detected: go." \
  "$(<"$ERROR_FILE")" \
  "mismatched language diagnostic"

if QUALITY_GATE_ERROR_FILE="$ERROR_FILE" bash "$ROOT/scripts/detect-languages.sh" --check app:format --working-directory "$FIXTURES/error/no-language"; then
  fail "empty project should not detect a language"
fi
assert_equal \
  "Could not detect a supported language. Expected go.mod, pyproject.toml, or package.json+tsconfig.json." \
  "$(<"$ERROR_FILE")" \
  "no-language diagnostic"

: > "$ERROR_FILE"
touch "$SUCCESS_FILE"
bash "$ROOT/scripts/render-summary.sh" \
  --check detect-only \
  --languages '["go"]' \
  --error-file "$ERROR_FILE" \
  --success-file "$SUCCESS_FILE" \
  --name-file "$SUMMARY_NAME_FILE" \
  --summary-file "$SUMMARY_FILE"
assert_equal "Detect Language" "$(<"$SUMMARY_NAME_FILE")" "single-language summary name"
assert_equal \
  $'### Quality Gate: Detect Language\nOutcome: success\nError: None\nLanguages Detected:\n- Go' \
  "$(<"$SUMMARY_FILE")" \
  "single-language summary layout"

bash "$ROOT/scripts/render-summary.sh" \
  --check detect-only \
  --languages '["go","python","typescript"]' \
  --error-file "$ERROR_FILE" \
  --success-file "$SUCCESS_FILE" \
  --name-file "$SUMMARY_NAME_FILE" \
  --summary-file "$SUMMARY_FILE"
assert_contains "$(<"$SUMMARY_FILE")" "- Go" "multi-language summary Go entry"
assert_contains "$(<"$SUMMARY_FILE")" "- Python" "multi-language summary Python entry"
assert_contains "$(<"$SUMMARY_FILE")" "- TypeScript" "multi-language summary TypeScript entry"

rm -f "$SUCCESS_FILE"
printf '%s\n' "Could not detect a supported language." > "$ERROR_FILE"
bash "$ROOT/scripts/render-summary.sh" \
  --check detect-only \
  --languages '[]' \
  --error-file "$ERROR_FILE" \
  --success-file "$SUCCESS_FILE" \
  --name-file "$SUMMARY_NAME_FILE" \
  --summary-file "$SUMMARY_FILE"
assert_contains "$(<"$SUMMARY_FILE")" "Outcome: failure" "no-language summary outcome"
assert_contains "$(<"$SUMMARY_FILE")" "Error: Could not detect a supported language." "no-language summary error"
assert_contains "$(<"$SUMMARY_FILE")" "Languages Detected: None" "no-language summary languages"

if QUALITY_GATE_ERROR_FILE="$ERROR_FILE" bash "$ROOT/scripts/validate-check.sh" 'app:[f]ormat'; then
  fail "invalid check should be rejected"
fi
assert_equal \
  "Invalid check 'app:[f]ormat'. Valid values: app:format app:lint app:strlint app:typecheck app:test detect-only" \
  "$(<"$ERROR_FILE")" \
  "invalid-check diagnostic"

printf '0123456789' > "$ERROR_FILE"
rm -f "$SUCCESS_FILE"
collected=$(bash "$ROOT/scripts/collect-error.sh" \
  --check app:format \
  --error-file "$ERROR_FILE" \
  --success-file "$SUCCESS_FILE" \
  --max-bytes 8)
assert_contains "$collected" "... error output truncated" "error truncation"
assert_contains "$collected" "0123456" "dynamic truncation head"
assert_contains "$collected" "9" "dynamic truncation tail"

bash "$ROOT/scripts/render-summary.sh" \
  --check app:format \
  --language typescript \
  --framework vue \
  --error-file "$ERROR_FILE" \
  --success-file "$SUCCESS_FILE" \
  --name-file "$SUMMARY_NAME_FILE" \
  --summary-file "$SUMMARY_FILE"
assert_equal "Format (Typescript - Vue)" "$(<"$SUMMARY_NAME_FILE")" "summary name"
assert_contains "$(<"$SUMMARY_FILE")" "Outcome: failure" "summary outcome"

QUALITY_GATE_ERROR_FILE="$ERROR_FILE" qg_format_error \
  $'oxfmt found formatting differences in 2 file(s).\n\nFiles requiring formatting:\n- src/app.ts\n- src/app.test.ts' \
  'npx --yes --loglevel=error oxfmt@0.66.0 --write .' \
  2>/dev/null
bash "$ROOT/scripts/render-summary.sh" \
  --check app:format \
  --language typescript \
  --framework vue \
  --error-file "$ERROR_FILE" \
  --success-file "$SUCCESS_FILE" \
  --name-file "$SUMMARY_NAME_FILE" \
  --summary-file "$SUMMARY_FILE"
format_summary=$(<"$SUMMARY_FILE")
assert_equal \
  $'### Quality Gate: Format (Typescript - Vue)\nOutcome: failure\nError:\n```text\noxfmt found formatting differences in 2 file(s).\n\nFiles requiring formatting:\n- src/app.ts\n- src/app.test.ts\n```\n\nHow to fix it:\n```text\nnpx --yes --loglevel=error oxfmt@0.66.0 --write .\n```' \
  "$format_summary" \
  "format summary layout"
assert_contains "$format_summary" "Error:" "format error section"
assert_contains "$format_summary" "How to fix it:" "format remediation section"
assert_contains "$format_summary" "src/app.ts" "format affected file"
if [[ "$format_summary" == *"Formatting diff:"* ]]; then
  fail "format summary should omit the complete diff"
fi

large_formatter_output=$(printf 'formatter line %03d\n' $(seq 1 201))
QUALITY_GATE_ERROR_FILE="$ERROR_FILE" qg_format_error \
  "oxfmt could not complete the formatting check." \
  'npx --yes --loglevel=error oxfmt@0.66.0 --write .' \
  "$large_formatter_output" \
  2>/dev/null
bash "$ROOT/scripts/render-summary.sh" \
  --check app:format \
  --language typescript \
  --framework vue \
  --error-file "$ERROR_FILE" \
  --success-file "$SUCCESS_FILE" \
  --name-file "$SUMMARY_NAME_FILE" \
  --summary-file "$SUMMARY_FILE"
bounded_format_summary=$(<"$SUMMARY_FILE")
assert_contains "$bounded_format_summary" "... diagnostics truncated; see the job logs for the complete output." "format output truncation"
if [[ "$bounded_format_summary" == *"formatter line 201"* ]]; then
  fail "format formatter output should be bounded"
fi

set +e
QUALITY_GATE_ERROR_FILE="$ERROR_FILE" qg_run_tool uv bash -c \
  'printf "setup noise\\nerror: The lockfile needs to be updated.\\nhint: To update the lockfile, run uv lock.\\n"; exit 2' \
  2>/dev/null
tool_status=$?
set -e
assert_equal "2" "$tool_status" "format tool failure status"
bash "$ROOT/scripts/render-summary.sh" \
  --check app:format \
  --language python \
  --error-file "$ERROR_FILE" \
  --success-file "$SUCCESS_FILE" \
  --name-file "$SUMMARY_NAME_FILE" \
  --summary-file "$SUMMARY_FILE"
format_tool_summary=$(<"$SUMMARY_FILE")
assert_contains "$format_tool_summary" "error: The lockfile needs to be updated." "format tool diagnostic"
assert_contains "$format_tool_summary" "hint: To update the lockfile, run uv lock." "format tool hint"
if [[ "$format_tool_summary" == *"setup noise"* ]]; then
  fail "format tool summary should omit setup noise"
fi

set +e
QUALITY_GATE_ERROR_FILE="$ERROR_FILE" qg_run_tool uv bash -c \
  'printf "setup noise\\nerror: The lockfile needs to be updated.\\nhint: To update the lockfile, run uv lock.\\n"; exit 2' \
  2>/dev/null
tool_status=$?
set -e
assert_equal "2" "$tool_status" "lint tool failure status"
bash "$ROOT/scripts/render-summary.sh" \
  --check app:lint \
  --language python \
  --error-file "$ERROR_FILE" \
  --success-file "$SUCCESS_FILE" \
  --name-file "$SUMMARY_NAME_FILE" \
  --summary-file "$SUMMARY_FILE"
lint_tool_summary=$(<"$SUMMARY_FILE")
assert_equal \
  $'### Quality Gate: Lint (Python)\nOutcome: failure\nError:\n```text\nerror: The lockfile needs to be updated.\n```\n\nHow to fix it:\n```text\nhint: To update the lockfile, run uv lock.\n```' \
  "$lint_tool_summary" \
  "lint summary layout"
if [[ "$lint_tool_summary" == *"Recent output:"* || "$lint_tool_summary" == *"setup noise"* ]]; then
  fail "lint summary should omit capture noise"
fi

QUALITY_GATE_ERROR_FILE="$ERROR_FILE" qg_tool_error \
  golangci-lint-install \
  $'download failed\nhint: verify network access and retry.' \
  2>/dev/null
bash "$ROOT/scripts/render-summary.sh" \
  --check app:lint \
  --language go \
  --error-file "$ERROR_FILE" \
  --success-file "$SUCCESS_FILE" \
  --name-file "$SUMMARY_NAME_FILE" \
  --summary-file "$SUMMARY_FILE"
lint_install_summary=$(<"$SUMMARY_FILE")
assert_contains "$lint_install_summary" "download failed" "lint installer diagnostic"
assert_contains "$lint_install_summary" "How to fix it:" "lint installer remediation section"
if [[ "$lint_install_summary" == *"Recent output:"* ]]; then
  fail "lint installer summary should omit recent output"
fi

bash "$ROOT/scripts/render-summary.sh" \
  --check app:format \
  --language typescript \
  --framework next \
  --error-file "$ERROR_FILE" \
  --success-file "$SUCCESS_FILE" \
  --name-file "$SUMMARY_NAME_FILE" \
  --summary-file "$SUMMARY_FILE"
assert_equal "Format (Typescript - Next.js)" "$(<"$SUMMARY_NAME_FILE")" "Next.js summary name"

QUALITY_GATE_ERROR_FILE="$ERROR_FILE" qg_typecheck_error \
  uv \
  $'setup noise\nerror: The lockfile needs to be updated.\nhint: To update the lockfile, run uv lock.' \
  2>/dev/null
rm -f "$SUCCESS_FILE"
bash "$ROOT/scripts/render-summary.sh" \
  --check app:typecheck \
  --language python \
  --error-file "$ERROR_FILE" \
  --success-file "$SUCCESS_FILE" \
  --name-file "$SUMMARY_NAME_FILE" \
  --summary-file "$SUMMARY_FILE"
typecheck_summary=$(<"$SUMMARY_FILE")
assert_contains "$typecheck_summary" "Error:" "typecheck error section"
assert_contains "$typecheck_summary" "error: The lockfile needs to be updated." "typecheck tool diagnostic"
assert_contains "$typecheck_summary" "hint: To update the lockfile, run uv lock." "typecheck tool hint"
assert_contains "$typecheck_summary" "How to fix it:" "typecheck remediation section"
if [[ "$typecheck_summary" == *"What was expected:"* || "$typecheck_summary" == *"#### Error"* || "$typecheck_summary" == *"setup noise"* ]]; then
  fail "typecheck summary should omit capture noise"
fi

QUALITY_GATE_ERROR_FILE="$ERROR_FILE" qg_typecheck_error \
  project-info \
  'Missing .node-version for TypeScript app:typecheck check. Add the Node.js major version used by the project.' \
  2>/dev/null
bash "$ROOT/scripts/render-summary.sh" \
  --check app:typecheck \
  --language typescript \
  --error-file "$ERROR_FILE" \
  --success-file "$SUCCESS_FILE" \
  --name-file "$SUMMARY_NAME_FILE" \
  --summary-file "$SUMMARY_FILE"
project_info_summary=$(<"$SUMMARY_FILE")
assert_contains "$project_info_summary" "Missing .node-version for TypeScript app:typecheck check." "project-info diagnostic"
assert_contains "$project_info_summary" "How to fix it:" "project-info remediation section"
assert_contains "$project_info_summary" "Add the Node.js major version used by the project." "project-info remediation"
if [[ "$project_info_summary" == *"What was expected:"* || "$project_info_summary" == *"See the typecheck diagnostics"* ]]; then
  fail "project-info summary should not include generated guidance"
fi

capture_env="$TEMP_DIR/bash-env"
capture_log="$TEMP_DIR/capture.log"
printf 'QUALITY_GATE_ERROR_FILE=%q\nQUALITY_GATE_OUTPUT_LOG=%q\nQUALITY_GATE_CHECK=app:lint\nsource %q\n' \
  "$ERROR_FILE" "$capture_log" "$ROOT/scripts/capture-failure.sh" > "$capture_env"
BASH_ENV="$capture_env" bash -c 'printf "outer\\n"; bash -c '\''printf "inner\\n"'\''' >/dev/null
assert_equal "1" "$(awk '$0 == "outer" { count++ } END { print count + 0 }' "$capture_log")" "outer capture count"
assert_equal "1" "$(awk '$0 == "inner" { count++ } END { print count + 0 }' "$capture_log")" "nested capture count"

: > "$ERROR_FILE"
capture_failure_env="$TEMP_DIR/capture-failure-env"
capture_failure_log="$TEMP_DIR/capture-failure.log"
printf 'QUALITY_GATE_ERROR_FILE=%q\nQUALITY_GATE_OUTPUT_LOG=%q\nQUALITY_GATE_CHECK=app:lint\nsource %q\n' \
  "$ERROR_FILE" "$capture_failure_log" "$ROOT/scripts/capture-failure.sh" > "$capture_failure_env"
set +e
BASH_ENV="$capture_failure_env" bash -c 'printf "lint diagnostic\\n"; false' >/dev/null
capture_status=$?
set -e
assert_equal "1" "$capture_status" "lint captured command status"
lint_fallback=$(<"$ERROR_FILE")
assert_contains "$lint_fallback" "Command failed (exit 1): false" "lint concise fallback"
if [[ "$lint_fallback" == *"Recent output:"* || "$lint_fallback" == *"lint diagnostic"* ]]; then
  fail "lint fallback should omit recent output"
fi

: > "$ERROR_FILE"
printf 'QUALITY_GATE_ERROR_FILE=%q\nQUALITY_GATE_OUTPUT_LOG=%q\nQUALITY_GATE_CHECK=app:test\nsource %q\n' \
  "$ERROR_FILE" "$capture_failure_log" "$ROOT/scripts/capture-failure.sh" > "$capture_failure_env"
set +e
BASH_ENV="$capture_failure_env" bash -c 'printf "test diagnostic\\n"; false' >/dev/null
capture_status=$?
set -e
assert_equal "1" "$capture_status" "test captured command status"
test_fallback=$(<"$ERROR_FILE")
assert_contains "$test_fallback" "Recent output:" "test recent output fallback"
assert_contains "$test_fallback" "test diagnostic" "test tool output fallback"

: > "$ERROR_FILE"
printf 'QUALITY_GATE_ERROR_FILE=%q\nQUALITY_GATE_OUTPUT_LOG=%q\nQUALITY_GATE_CHECK=app:strlint\nsource %q\n' \
  "$ERROR_FILE" "$capture_failure_log" "$ROOT/scripts/capture-failure.sh" > "$capture_failure_env"
set +e
BASH_ENV="$capture_failure_env" bash -c 'printf "ast-grep diagnostic\n"; false' >/dev/null
capture_status=$?
set -e
assert_equal "1" "$capture_status" "structural-lint captured command status"
strlint_fallback=$(<"$ERROR_FILE")
assert_contains "$strlint_fallback" "Recent output:" "structural-lint recent output fallback"
assert_contains "$strlint_fallback" "ast-grep diagnostic" "structural-lint tool output fallback"
bash "$ROOT/scripts/render-summary.sh" \
  --check app:strlint \
  --language python \
  --error-file "$ERROR_FILE" \
  --success-file "$SUCCESS_FILE" \
  --name-file "$SUMMARY_NAME_FILE" \
  --summary-file "$SUMMARY_FILE"
strlint_summary=$(<"$SUMMARY_FILE")
assert_contains "$strlint_summary" $'Error:\n```text\nCommand failed (exit 1): false\n```' "structural-lint command section"
assert_contains "$strlint_summary" $'Recent output:\n```text\n' "structural-lint fenced output"
assert_contains "$strlint_summary" "ast-grep diagnostic" "structural-lint diagnostic in summary"
if [[ "$strlint_summary" == *$'Recent output:\nast-grep diagnostic'* ]]; then
  fail "structural-lint output should be fenced"
fi

: > "$ERROR_FILE"
printf 'QUALITY_GATE_ERROR_FILE=%q\nQUALITY_GATE_OUTPUT_LOG=%q\nQUALITY_GATE_CHECK=app:typecheck\nsource %q\n' \
  "$ERROR_FILE" "$capture_failure_log" "$ROOT/scripts/capture-failure.sh" > "$capture_failure_env"
set +e
BASH_ENV="$capture_failure_env" bash -c 'printf "typecheck noise\\n"; false' >/dev/null
capture_status=$?
set -e
assert_equal "1" "$capture_status" "typecheck captured command status"
typecheck_fallback=$(<"$ERROR_FILE")
assert_contains "$typecheck_fallback" "Command failed (exit 1): false" "typecheck concise fallback"
if [[ "$typecheck_fallback" == *"Recent output:"* || "$typecheck_fallback" == *"typecheck noise"* || "$typecheck_fallback" == *"How to fix it:"* ]]; then
  fail "typecheck fallback should omit recent output"
fi

: > "$ERROR_FILE"
printf 'QUALITY_GATE_ERROR_FILE=%q\nQUALITY_GATE_OUTPUT_LOG=%q\nQUALITY_GATE_CHECK=app:format\nsource %q\n' \
  "$ERROR_FILE" "$capture_failure_log" "$ROOT/scripts/capture-failure.sh" > "$capture_failure_env"
set +e
BASH_ENV="$capture_failure_env" bash -c 'printf "format setup noise\\n"; false' >/dev/null
capture_status=$?
set -e
assert_equal "1" "$capture_status" "format captured command status"
format_fallback=$(<"$ERROR_FILE")
assert_contains "$format_fallback" "Command failed (exit 1): false" "format concise fallback"
if [[ "$format_fallback" == *"Recent output:"* || "$format_fallback" == *"format setup noise"* ]]; then
  fail "format fallback should omit recent output"
fi

# A slow tee makes the asynchronous process substitution lag behind the shell:
# the capture must wait for it before the trap reads the log and before exit.
slow_tee_bin="$TEMP_DIR/slow-tee-bin"
mkdir -p "$slow_tee_bin"
printf '#!/usr/bin/env bash\nsleep 0.5\nexec %q "$@"\n' "$(command -v tee)" > "$slow_tee_bin/tee"
chmod +x "$slow_tee_bin/tee"
slow_capture_log="$TEMP_DIR/slow-capture.log"
printf 'QUALITY_GATE_ERROR_FILE=%q\nQUALITY_GATE_OUTPUT_LOG=%q\nQUALITY_GATE_CHECK=app:test\nsource %q\n' \
  "$ERROR_FILE" "$slow_capture_log" "$ROOT/scripts/capture-failure.sh" > "$capture_failure_env"
: > "$ERROR_FILE"
PATH="$slow_tee_bin:$PATH" BASH_ENV="$capture_failure_env" bash -c 'printf "slow outer\\n"' >/dev/null
assert_equal "slow outer" "$(cat "$slow_capture_log" 2>/dev/null)" "slow tee output flushed before exit"
assert_equal "" "$(<"$ERROR_FILE")" "slow tee success leaves no error"

rm -f "$slow_capture_log"
set +e
PATH="$slow_tee_bin:$PATH" BASH_ENV="$capture_failure_env" bash -c 'printf "slow test diagnostic\\n"; false' >/dev/null
capture_status=$?
set -e
assert_equal "1" "$capture_status" "slow tee captured command status"
slow_fallback=$(<"$ERROR_FILE")
assert_contains "$slow_fallback" "Command failed (exit 1): false" "slow tee failure command"
assert_contains "$slow_fallback" $'Recent output:\nslow test diagnostic' "slow tee recent output"

: > "$ERROR_FILE"
set +e
PATH="$slow_tee_bin:$PATH" BASH_ENV="$capture_failure_env" bash -c 'printf "visible\\n"; printf "visible error\\n" >&2; exit 3' > "$TEMP_DIR/slow-stdout" 2>&1
capture_status=$?
set -e
assert_equal "3" "$capture_status" "slow tee explicit exit status"
assert_equal $'visible\nvisible error' "$(<"$TEMP_DIR/slow-stdout")" "slow tee still forwards output"
assert_equal "" "$(<"$ERROR_FILE")" "explicit exit does not trigger the error trap"

background_started=$(date +%s)
background_pid_file="$TEMP_DIR/background.pid"
PATH="$slow_tee_bin:$PATH" BASH_ENV="$capture_failure_env" \
  bash -c 'sleep 20 & printf "%s\n" "$!" > "$1"; printf "with background\\n"' _ "$background_pid_file" >/dev/null 2>&1
background_elapsed=$(($(date +%s) - background_started))
kill "$(<"$background_pid_file")" 2>/dev/null || true
[[ "$background_elapsed" -lt 12 ]] || fail "background process holding the output pipe must not block exit (${background_elapsed}s)"

EXPECTED_FAILURE_SUMMARY=$(mktemp)
bash "$ROOT/scripts/render-summary.sh" \
  --check app:typecheck \
  --language python \
  --error-file "$ERROR_FILE" \
  --success-file "$SUCCESS_FILE" \
  --name-file "$SUMMARY_NAME_FILE" \
  --summary-file "$EXPECTED_FAILURE_SUMMARY" \
  --expected-failure
assert_equal "Type Check (Python)" "$(<"$SUMMARY_NAME_FILE")" "expected-failure summary name"
assert_contains "$(<"$EXPECTED_FAILURE_SUMMARY")" "## Test" "expected-failure section"
assert_contains "$(<"$EXPECTED_FAILURE_SUMMARY")" "Test scenario: expected failure" "expected-failure scenario"
assert_contains "$(<"$EXPECTED_FAILURE_SUMMARY")" "Outcome: failure" "expected-failure outcome"
assert_contains "$(<"$EXPECTED_FAILURE_SUMMARY")" "Expected outcome: failure" "expected-failure expected outcome"

touch "$SUCCESS_FILE"
: > "$ERROR_FILE"
if bash "$ROOT/scripts/render-summary.sh" \
  --check app:typecheck \
  --language python \
  --error-file "$ERROR_FILE" \
  --success-file "$SUCCESS_FILE" \
  --name-file "$SUMMARY_NAME_FILE" \
  --summary-file "$EXPECTED_FAILURE_SUMMARY" \
  --expected-failure 2>/dev/null; then
  fail "render-summary.sh should fail when expected failure unexpectedly succeeds"
fi
assert_contains "$(<"$EXPECTED_FAILURE_SUMMARY")" "Outcome: success" "expected-failure dynamic success outcome"
rm -f "$EXPECTED_FAILURE_SUMMARY" "$SUCCESS_FILE"

project_info=$(node "$ROOT/typescript/scripts/project-info.js" "$ROOT/typescript/fixtures/vue/pass")
assert_contains "$project_info" "framework=vue" "Vue framework detection"
assert_contains "$project_info" "react=false" "React detection"

project_info=$(node "$ROOT/typescript/scripts/project-info.js" "$ROOT/typescript/fixtures/next/pass")
assert_contains "$project_info" "framework=next" "Next.js framework detection"
assert_contains "$project_info" "react=true" "Next.js React detection"

project_info=$(node "$ROOT/typescript/scripts/project-info.js" "$ROOT/typescript/fixtures/nuxt/pass" --check app:test)
assert_contains "$project_info" "manager=pnpm" "pnpm detection"
assert_contains "$project_info" "version=10.15.0" "pnpm version detection"
assert_contains "$project_info" "framework=nuxt" "Nuxt framework detection"

project_info_flags_first=$(node "$ROOT/typescript/scripts/project-info.js" --check app:test "$ROOT/typescript/fixtures/nuxt/pass")
assert_equal "$project_info" "$project_info_flags_first" "project-info flags-first argument parsing"

project_info_named_dir=$(node "$ROOT/typescript/scripts/project-info.js" --check app:test --working-directory "$ROOT/typescript/fixtures/nuxt/pass")
assert_equal "$project_info" "$project_info_named_dir" "project-info --working-directory argument parsing"

if node "$ROOT/typescript/scripts/project-info.js" "$FIXTURES/error/ts-no-lockfile" --require-package-manager 2>"$ERROR_FILE"; then
  fail "TypeScript project without lockfile should be rejected"
fi
assert_equal \
  "No lockfile found for TypeScript project. Commit pnpm-lock.yaml (pnpm) or package-lock.json (npm)." \
  "$(<"$ERROR_FILE")" \
  "missing-lockfile diagnostic"

printf '{"name": "test", "packageManager": "pnpm@"}' > "$TEMP_DIR/package.json"
touch "$TEMP_DIR/pnpm-lock.yaml"
if node "$ROOT/typescript/scripts/project-info.js" "$TEMP_DIR" --require-package-manager 2>"$ERROR_FILE"; then
  fail "TypeScript project with empty pnpm version should be rejected"
fi
assert_equal \
  "package.json must declare packageManager as pnpm@<version>." \
  "$(<"$ERROR_FILE")" \
  "empty-pnpm-version diagnostic"

printf '{"name": "test", "packageManager": "pnpm@10.15.0\\nmanager=npm"}' > "$TEMP_DIR/package.json"
if node "$ROOT/typescript/scripts/project-info.js" "$TEMP_DIR" --require-package-manager 2>"$ERROR_FILE"; then
  fail "TypeScript project with newline in packageManager should be rejected"
fi
assert_equal \
  "package.json must declare packageManager as pnpm@<version>." \
  "$(<"$ERROR_FILE")" \
  "newline-package-manager diagnostic"

for script in \
  "$ROOT/go/scripts/check.sh" \
  "$ROOT/python/scripts/check.sh" \
  "$ROOT/typescript/scripts/check.sh"; do
  if QUALITY_GATE_ERROR_FILE="$ERROR_FILE" bash "$script" --check invalid; then
    fail "$script should reject an unknown check"
  fi
  assert_equal "Unknown check: invalid" "$(<"$ERROR_FILE")" "$(basename "$(dirname "$script")") check contract"
done

# shellcheck disable=SC1091
source "$ROOT/scripts/lib/tools.sh"
RULES_DIR="$TEMP_DIR/strlint-rules"

root_rules_selected() {
  (cd -- "$1" && qg_root_ast_grep_rules_selected)
}

mkdir -p "$RULES_DIR/unrelated/rules"
printf 'roles:\n  admin: [read]\n' > "$RULES_DIR/unrelated/rules/authz.yaml"
if output=$(root_rules_selected "$RULES_DIR/unrelated"); then
  fail "rules/ without an ast-grep project configuration should not select the repository-local scan"
fi
assert_contains "$output" "rules/ has no ast-grep project configuration" "unrelated rules/ notice"

mkdir -p "$RULES_DIR/none"
if output=$(root_rules_selected "$RULES_DIR/none"); then
  fail "a project without sgconfig.yaml or rules/ should not select the repository-local scan"
fi
assert_equal "" "$output" "project without repository-local rules is silent"

mkdir -p "$RULES_DIR/root-yaml"
printf 'ruleDirs:\n  - lint\n' > "$RULES_DIR/root-yaml/sgconfig.yaml"
root_rules_selected "$RULES_DIR/root-yaml" > /dev/null ||
  fail "root sgconfig.yaml should select the repository-local scan"

mkdir -p "$RULES_DIR/root-yml/rules"
printf 'ruleDirs:\n  - rules\n' > "$RULES_DIR/root-yml/sgconfig.yml"
root_rules_selected "$RULES_DIR/root-yml" > /dev/null ||
  fail "rules/ with a root sgconfig.yml should select the repository-local scan"

mkdir -p "$RULES_DIR/parent/service/rules"
printf 'ruleDirs:\n  - lint\n' > "$RULES_DIR/parent/sgconfig.yaml"
root_rules_selected "$RULES_DIR/parent/service" > /dev/null ||
  fail "rules/ with a parent sgconfig.yaml should select the repository-local scan"
assert_equal \
  "$RULES_DIR/parent/sgconfig.yaml" \
  "$(cd -- "$RULES_DIR/parent/service" && qg_find_ast_grep_project_config)" \
  "nearest ast-grep project configuration"

for script in \
  "$ROOT/go/scripts/check.sh" \
  "$ROOT/python/scripts/check.sh" \
  "$ROOT/typescript/scripts/check.sh"; do
  grep -q '^  if qg_root_ast_grep_rules_selected; then$' "$script" ||
    fail "$script should select the repository-local scan with qg_root_ast_grep_rules_selected"
  if grep -q -- '-d rules ]]' "$script"; then
    fail "$script should not select the repository-local scan by the rules/ directory name alone"
  fi
done

# golangci-lint version pinned by a Go project.
# shellcheck disable=SC1091
source "$ROOT/go/scripts/lib/golangci-lint.sh"
LINT_DIR="$TEMP_DIR/golangci-lint"
mkdir -p "$LINT_DIR/default" "$LINT_DIR/go-mod" "$LINT_DIR/pseudo" "$LINT_DIR/tool-versions" "$LINT_DIR/version-file" "$LINT_DIR/invalid"
printf 'module example.com/app\n\ngo 1.26.1\n' > "$LINT_DIR/default/go.mod"
printf 'module example.com/app\n\ngo 1.26.1\n\nrequire (\n\tgithub.com/golangci/golangci-lint/v2 v2.15.0 // indirect\n)\n' > "$LINT_DIR/go-mod/go.mod"
printf 'module example.com/app\n\ngo 1.26.1\n\nrequire github.com/golangci/golangci-lint/v2 v2.15.1-0.20261101000000-0123456789ab\n' > "$LINT_DIR/pseudo/go.mod"
cp "$LINT_DIR/go-mod/go.mod" "$LINT_DIR/tool-versions/go.mod"
printf 'golang 1.26.1\ngolangci-lint 2.14.0 # lint\n' > "$LINT_DIR/tool-versions/.tool-versions"
cp "$LINT_DIR/tool-versions/go.mod" "$LINT_DIR/tool-versions/.tool-versions" "$LINT_DIR/version-file/"
printf '\n  v2.13.1  \n' > "$LINT_DIR/version-file/.golangci-lint-version"
printf 'latest\n' > "$LINT_DIR/invalid/.golangci-lint-version"

assert_equal "$QG_GOLANGCI_LINT_DEFAULT_VERSION" "$(qg_golangci_lint_version "$LINT_DIR/default")" "default golangci-lint version"
assert_equal "2.15.0" "$(qg_golangci_lint_version "$LINT_DIR/go-mod")" "golangci-lint version from go.mod"
assert_equal "$QG_GOLANGCI_LINT_DEFAULT_VERSION" "$(qg_golangci_lint_version "$LINT_DIR/pseudo")" "go.mod pseudo-version is ignored"
assert_equal "2.14.0" "$(qg_golangci_lint_version "$LINT_DIR/tool-versions")" ".tool-versions takes precedence over go.mod"
assert_equal "2.13.1" "$(qg_golangci_lint_version "$LINT_DIR/version-file")" ".golangci-lint-version takes precedence over .tool-versions"
if output=$(qg_golangci_lint_version "$LINT_DIR/invalid"); then
  fail "an invalid .golangci-lint-version should be rejected"
fi
assert_contains "$output" "Invalid golangci-lint version 'latest' in .golangci-lint-version" "invalid golangci-lint version diagnostic"
qg_golangci_lint_archive_sha256 "$QG_GOLANGCI_LINT_DEFAULT_VERSION" > /dev/null ||
  fail "the default golangci-lint version should have a pinned archive sha256"
assert_equal \
  "$ROOT/go/.golangci.yml" \
  "$(qg_golangci_lint_config_files "$LINT_DIR/default" "$ROOT/go")" \
  "organization golangci-lint fallback configuration"

# Go caches of each check. The stub go answers go env and records go install.
STUB_BIN="$TEMP_DIR/stub-bin"
STUB_LOG="$TEMP_DIR/stub.log"
mkdir -p "$STUB_BIN"
cat > "$STUB_BIN/go" << 'EOF'
#!/usr/bin/env bash
case "$1" in
  env)
    shift
    for name in "$@"; do
      case "$name" in
        GOVERSION) echo go1.26.10 ;;
        GOMODCACHE) echo /cache/mod ;;
        GOCACHE) echo /cache/build ;;
      esac
    done
    ;;
  install)
    printf 'go install %s GOTOOLCHAIN=%s\n' "$2" "${GOTOOLCHAIN:-}" >> "$STUB_LOG"
    printf '#!/usr/bin/env bash\ncase "$1" in\n  version) echo "golangci-lint has version %s built with go1.27.0" ;;\n  config) exit 0 ;;\n  run) echo "0 issues." ;;\nesac\n' \
      "${2##*@}" > "$GOBIN/golangci-lint"
    chmod +x "$GOBIN/golangci-lint"
    ;;
  *)
    exit 2
    ;;
esac
EOF
cat > "$STUB_BIN/uname" << 'EOF'
#!/usr/bin/env bash
case "$1" in
  -s) echo Linux ;;
  -m) echo x86_64 ;;
esac
EOF
chmod +x "$STUB_BIN/go" "$STUB_BIN/uname"
export STUB_LOG

cache_key() {
  PATH="$STUB_BIN:$PATH" GOLANGCI_LINT_CACHE=/cache/lint bash "$ROOT/go/scripts/cache-key.sh" \
    --action-directory "$ROOT/go" "$@"
}

CACHE_DIR="$TEMP_DIR/cache-project"
mkdir -p "$CACHE_DIR"
printf 'module example.com/app\n\ngo 1.26.1\n\ntoolchain go1.26.10\n' > "$CACHE_DIR/go.mod"
printf 'example.com/dep v1.0.0 h1:abc=\n' > "$CACHE_DIR/go.sum"
WEEK=$(date -u +%G-W%V)

lint_records=$(cache_key --check app:lint --working-directory "$CACHE_DIR" --scope ./backend/)
lint_key=$(sed -n 's/^key=//p' <<< "$lint_records")
[[ "$lint_key" =~ ^quality-gate-go-lint-Linux-x86_64-backend-go1\.26\.10-golangci-lint-${QG_GOLANGCI_LINT_DEFAULT_VERSION//./\\.}-[0-9a-f]{16}-${WEEK}$ ]] ||
  fail "unexpected app:lint cache key: $lint_key"
assert_equal \
  "${lint_key%"$WEEK"}"$'\n'"quality-gate-go-lint-Linux-x86_64-backend-go1.26.10-golangci-lint-$QG_GOLANGCI_LINT_DEFAULT_VERSION-"$'\n'"quality-gate-go-lint-Linux-x86_64-backend-" \
  "$(sed -n 's/^restore-key=//p' <<< "$lint_records")" \
  "app:lint restore keys, most specific first"
assert_equal "/cache/lint" "$(sed -n 's/^path=//p' <<< "$lint_records")" "app:lint saves only the golangci-lint cache"

typecheck_records=$(cache_key --check app:typecheck --working-directory "$CACHE_DIR" --scope backend)
typecheck_key=$(sed -n 's/^key=//p' <<< "$typecheck_records")
[[ "$typecheck_key" =~ ^quality-gate-go-build-Linux-x86_64-backend-go1\.26\.10-[0-9a-f]{16}-${WEEK}$ ]] ||
  fail "unexpected app:typecheck cache key: $typecheck_key"
assert_equal $'/cache/mod\n/cache/build' "$(sed -n 's/^path=//p' <<< "$typecheck_records")" "app:typecheck cached directories"
assert_equal "" "$(sed -n 's/^extra-key=//p' <<< "$typecheck_records")" "app:typecheck restores no other cache"
assert_equal "$typecheck_key" "$(sed -n 's/^extra-key=//p' <<< "$lint_records")" "app:lint restores the app:typecheck build cache"
assert_equal \
  "$(sed -n 's/^restore-key=//p' <<< "$typecheck_records")" \
  "$(sed -n 's/^extra-restore-key=//p' <<< "$lint_records")" \
  "app:lint falls back to the app:typecheck restore keys"
assert_equal $'/cache/mod\n/cache/build' "$(sed -n 's/^extra-path=//p' <<< "$lint_records")" "app:lint restored build directories"
assert_equal "" "$(cache_key --check app:strlint --working-directory "$CACHE_DIR" --scope backend)" "app:strlint has no Go cache"
assert_contains "$(cache_key --check app:test --working-directory "$CACHE_DIR" --scope .)" "key=quality-gate-go-test-Linux-x86_64-root-go1.26.10-" "root project cache scope"
assert_contains "$(cache_key --check app:format --working-directory "$CACHE_DIR" --scope 'services/api v2')" "key=quality-gate-go-format-Linux-x86_64-services_api_v2-go1.26.10-" "nested project cache scope"

printf 'example.com/dep v1.1.0 h1:def=\n' > "$CACHE_DIR/go.sum"
changed_records=$(cache_key --check app:lint --working-directory "$CACHE_DIR" --scope backend)
[[ "$(sed -n 's/^key=//p' <<< "$changed_records")" != "$lint_key" ]] ||
  fail "a go.sum change should change the app:lint cache key"
assert_contains "$changed_records" "restore-key=quality-gate-go-lint-Linux-x86_64-backend-"$'\n' "a go.sum change keeps the broad restore key"
printf 'version: "2"\n' > "$CACHE_DIR/.golangci.yml"
[[ "$(cache_key --check app:lint --working-directory "$CACHE_DIR" --scope backend | sed -n 's/^key=//p')" != "$(sed -n 's/^key=//p' <<< "$changed_records")" ]] ||
  fail "a project golangci-lint configuration should change the app:lint cache key"

# golangci-lint installation of app:lint, with stubs for go, uname and curl.
LINT_PROJECT="$TEMP_DIR/lint-project"
mkdir -p "$LINT_PROJECT"
printf 'module example.com/app\n\ngo 1.27.0\n' > "$LINT_PROJECT/go.mod"

run_lint_check() {
  local tools=$1
  shift
  : > "$ERROR_FILE"
  : > "$STUB_LOG"
  PATH="$STUB_BIN:$PATH" QUALITY_GATE_TOOL_CACHE="$tools" QUALITY_GATE_ERROR_FILE="$ERROR_FILE" \
    bash "$ROOT/go/scripts/check.sh" --check app:lint --working-directory "$LINT_PROJECT" --action-directory "$ROOT/go" "$@"
}

# A release binary built with an older Go than the project targets.
mkdir -p "$TEMP_DIR/tools-old-go/bin"
cat > "$TEMP_DIR/tools-old-go/bin/golangci-lint" << EOF
#!/usr/bin/env bash
case "\$1" in
  version) echo "golangci-lint has version $QG_GOLANGCI_LINT_DEFAULT_VERSION built with go1.26.2" ;;
  config) echo "Error: can't load config: the Go language version (go1.26) used to build golangci-lint is lower than the targeted Go version (1.27.0)"; exit 3 ;;
  run) echo "old binary ran"; exit 1 ;;
esac
EOF
chmod +x "$TEMP_DIR/tools-old-go/bin/golangci-lint"
output=$(run_lint_check "$TEMP_DIR/tools-old-go" 2>&1) || fail "app:lint should build golangci-lint when the binary does not support the project Go version: $output"
assert_contains "$output" "this binary does not support the Go version of the project, installing it with go install" "golangci-lint Go version fallback notice"
assert_contains "$output" "0 issues." "golangci-lint built from source runs"
assert_equal "go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v$QG_GOLANGCI_LINT_DEFAULT_VERSION GOTOOLCHAIN=auto" "$(<"$STUB_LOG")" "golangci-lint go install fallback"

# A pinned version without a release checksum.
printf '2.13.1\n' > "$LINT_PROJECT/.golangci-lint-version"
output=$(run_lint_check "$TEMP_DIR/tools-unpinned" 2>&1) || fail "app:lint should go install a version without a pinned checksum: $output"
assert_contains "$output" "golangci-lint 2.13.1: no pinned release binary for this version or platform" "unpinned golangci-lint version notice"
assert_equal "go install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.13.1 GOTOOLCHAIN=auto" "$(<"$STUB_LOG")" "unpinned golangci-lint go install"

# An invalid pinned version.
printf 'latest\n' > "$LINT_PROJECT/.golangci-lint-version"
if run_lint_check "$TEMP_DIR/tools-invalid" > /dev/null 2>&1; then
  fail "app:lint should reject an invalid .golangci-lint-version"
fi
assert_contains "$(<"$ERROR_FILE")" "Invalid golangci-lint version 'latest' in .golangci-lint-version" "invalid golangci-lint version check diagnostic"
rm -f "$LINT_PROJECT/.golangci-lint-version"

# A corrupted release archive.
cat > "$STUB_BIN/curl" << 'EOF'
#!/usr/bin/env bash
while [[ $# -gt 0 ]]; do
  if [[ "$1" == -o ]]; then
    echo corrupted > "$2"
    exit 0
  fi
  shift
done
exit 2
EOF
chmod +x "$STUB_BIN/curl"
if run_lint_check "$TEMP_DIR/tools-corrupted" > /dev/null 2>&1; then
  fail "app:lint should reject a golangci-lint archive with the wrong sha256"
fi
lint_install_error=$(<"$ERROR_FILE")
assert_contains "$lint_install_error" "golangci-lint $QG_GOLANGCI_LINT_DEFAULT_VERSION could not be installed." "golangci-lint archive mismatch diagnostic"
assert_contains "$lint_install_error" "sha256 mismatch for golangci-lint" "golangci-lint archive sha256 mismatch"
assert_contains "$lint_install_error" "How to fix it:" "golangci-lint archive mismatch remediation"
[[ ! -e "$TEMP_DIR/tools-corrupted/dl/golangci-lint-$QG_GOLANGCI_LINT_DEFAULT_VERSION-linux-amd64.tar.gz" ]] ||
  fail "the corrupted golangci-lint archive should be deleted"
assert_equal "" "$(<"$STUB_LOG")" "no go install after a corrupted release archive"
rm -f "$STUB_BIN/curl"

printf 'portable quality-gate script tests passed\n'
