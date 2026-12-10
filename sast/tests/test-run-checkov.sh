#!/usr/bin/env bash
# Portable tests for scripts/run-checkov.sh and its checkov_opts input
# (CHECKOV_OPTS). checkov is a stub that records its arguments, so no network
# or real scanner is involved. Checks that the script:
# - writes the empty report and does not call checkov when ENABLE_CHECKOV is not
#   "true";
# - calls checkov as before when CHECKOV_OPTS is empty (no empty argument);
# - splits CHECKOV_OPTS into one argument per word, including the example of
#   the checkov_opts description in sast/action.yml, without glob expansion;
# - merges every --skip-check of CHECKOV_OPTS (--skip-check V, --skip-check=V,
#   an argparse abbreviation) into the single --skip-check argument that carries
#   the default list: checkov 3.3.8 only splits a --skip-check on commas when it
#   is the only one, so a second one would stop the whole default list from
#   matching any check;
# - keeps the --skip-path entries of checkov-skip-paths.txt and the ones of
#   CHECKOV_OPTS together;
# - passes a --skip-check without a value to checkov, which reports it, and
#   fails the step with the exit status of checkov.
# The real checkov 3.3.8 gives the same results as the model below
# (effective_skip_checks), but the portable job does not install it.

set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
runner="$script_dir/../scripts/run-checkov.sh"
action_yml="$script_dir/../action.yml"

tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

stub_dir="$tmp_dir/stub"
mkdir -p "$stub_dir"
cat >"$stub_dir/checkov" <<'STUB'
#!/usr/bin/env bash
printf 'called\n' >>"$STUB_CALLS"
printf '%s\n' "$@" >"$STUB_LOG"
exit "${STUB_EXIT:-0}"
STUB
chmod +x "$stub_dir/checkov"

default_skip_checks='CKV_GHA_3,CKV_GHA_5,CKV_GHA_6,CKV_GHA_7,CKV_DOCKER_2,CKV_K8S_11,CKV2_K8S_6,CKV_K8S_21,CKV_OPENAPI*'

args=()
status=0
work_dir=
stub_calls=

# run_checkov [VAR=value ...]: runs the script in an empty work directory with
# the stub on PATH and ENABLE_CHECKOV=true unless overridden by an argument.
# Leaves the arguments checkov received in args and the exit status in status.
run_checkov() {
  work_dir=$(mktemp -d "$tmp_dir/work.XXXXXX")
  stub_calls="$work_dir.calls"
  : >"$stub_calls"
  rm -f "$work_dir.log"
  status=0
  (
    cd "$work_dir"
    if [[ -n "${SKIP_PATHS:-}" ]]; then
      printf '%s\n' "$SKIP_PATHS" >checkov-skip-paths.txt
    fi
    # A file for a glob in CHECKOV_OPTS to match.
    : >match.md
    env -u CHECKOV_OPTS ENABLE_CHECKOV=true PATH="$stub_dir:$PATH" \
      STUB_LOG="$work_dir.log" STUB_CALLS="$stub_calls" "$@" bash "$runner" >/dev/null
  ) || status=$?
  args=()
  [[ -f "$work_dir.log" ]] && mapfile -t args <"$work_dir.log"
  return 0
}

# effective_skip_checks: the check IDs checkov 3.3.8 skips for the --skip-check
# arguments in args. action=append gives one entry per --skip-check, and
# convert_csv_string_arg_to_list splits on commas only when there is one entry;
# with several, each entry is one whole check ID (the bug of DEV-1085).
effective_skip_checks() {
  local i
  local values=()
  for ((i = 0; i < ${#args[@]}; i++)); do
    case "${args[i]}" in
    --skip-check) values+=("${args[i + 1]}") ;;
    --skip-check=*) values+=("${args[i]#*=}") ;;
    esac
  done
  if ((${#values[@]} == 1)); then
    printf '%s\n' "${values[0]}" | tr ',' '\n'
  else
    printf '%s\n' "${values[@]}"
  fi
}

# count_arg <value>: how many arguments checkov received equal to <value>.
count_arg() {
  local n=0 a
  for a in "${args[@]}"; do
    [[ "$a" == "$1" ]] && n=$((n + 1))
  done
  echo "$n"
}

# has_pair <flag> <value>: checkov received <flag> immediately followed by <value>.
has_pair() {
  local i
  for ((i = 0; i + 1 < ${#args[@]}; i++)); do
    [[ "${args[i]}" == "$1" && "${args[i + 1]}" == "$2" ]] && return 0
  done
  return 1
}

# expect_skip_checks <label> <extra IDs, comma separated or empty>: checkov
# skips the default list plus the extra IDs, from a single --skip-check argument.
expect_skip_checks() {
  local label=$1 extra=$2 expected actual
  [[ "$status" == 0 ]] || fail "$label: the script exited $status"
  [[ "$(count_arg --skip-check)" == 1 ]] ||
    fail "$label: expected one --skip-check argument, got $(count_arg --skip-check)"
  expected=$(printf '%s\n' "$default_skip_checks${extra:+,$extra}" | tr ',' '\n' | sort)
  actual=$(effective_skip_checks | sort)
  [[ "$actual" == "$expected" ]] ||
    fail "$label: checkov skips
$actual
expected
$expected"
}

# expect_clean_args <label>: no argument is empty or holds whitespace, so a
# whole checkov_opts value does not travel as one argument.
expect_clean_args() {
  local a
  for a in "${args[@]}"; do
    [[ -n "$a" ]] || fail "$1: checkov received an empty argument"
    [[ "$a" != *[[:space:]]* ]] || fail "$1: checkov received an argument with whitespace: $a"
  done
}

# Disabled: the empty report is written and checkov is not called.
run_checkov ENABLE_CHECKOV=false CHECKOV_OPTS='--skip-check CKV_DOCKER_3'
[[ "$status" == 0 ]] || fail "disabled: the script exited $status"
[[ ! -s "$stub_calls" ]] || fail 'disabled: checkov was called'
[[ "$(<"$work_dir/checkov-report.json")" == '{"results":{"failed_checks":[]}}' ]] ||
  fail 'disabled: checkov-report.json is not the empty report'

# Base: no checkov_opts, as before (the case fixed in 1b28c19: no empty argument).
base_args=(-d . --quiet --compact --soft-fail --skip-download --skip-check "$default_skip_checks"
  -o cli -o sarif -o json --output-file-path 'console,checkov-sarif.sarif,checkov-report.json')
for opts_env in CHECKOV_OPTS= 'CHECKOV_OPTS=   ' ''; do
  if [[ -n "$opts_env" ]]; then
    run_checkov "$opts_env"
  else
    run_checkov
  fi
  [[ "$status" == 0 ]] || fail "base ($opts_env): the script exited $status"
  [[ "${#args[@]}:${args[*]}" == "${#base_args[@]}:${base_args[*]}" ]] ||
    fail "base ($opts_env): checkov received: ${args[*]}"
done

# The example of the checkov_opts description in sast/action.yml.
example=$(sed -n '/^  checkov_opts:/,/^  [a-z_]*:$/p' "$action_yml" | sed -n 's/.*e\.g\. \([^)]*\)).*/\1/p')
[[ "$example" == '--skip-path node_modules --skip-check CKV_DOCKER_2' ]] ||
  fail "the example of the checkov_opts description is '$example'"

# (a) the example: both arguments apply, each word is an argument.
run_checkov CHECKOV_OPTS="$example"
expect_skip_checks 'example of the input description' CKV_DOCKER_2
has_pair --skip-path node_modules || fail 'example: --skip-path node_modules is not passed on'
expect_clean_args 'example'
[[ "$(count_arg --skip-path)" == 1 ]] || fail 'example: expected a single --skip-path'

# (b) --skip-check V adds to the default list.
run_checkov CHECKOV_OPTS='--skip-check CKV_DOCKER_3'
expect_skip_checks '--skip-check V' CKV_DOCKER_3
expect_clean_args '--skip-check V'

# (c) --skip-check=V adds to the default list.
run_checkov CHECKOV_OPTS='--skip-check=CKV_DOCKER_3'
expect_skip_checks '--skip-check=V' CKV_DOCKER_3
expect_clean_args '--skip-check=V'

# Several --skip-check, with comma lists, in both forms, among other options.
run_checkov CHECKOV_OPTS='--framework dockerfile --skip-check CKV_DOCKER_3,CKV_DOCKER_4 --skip-check=CKV_DOCKER_5 --check CKV_DOCKER_1'
expect_skip_checks 'several --skip-check' CKV_DOCKER_3,CKV_DOCKER_4,CKV_DOCKER_5
has_pair --framework dockerfile || fail 'several --skip-check: --framework dockerfile is lost'
has_pair --check CKV_DOCKER_1 || fail 'several --skip-check: --check CKV_DOCKER_1 is lost'
expect_clean_args 'several --skip-check'

# The abbreviations argparse accepts for --skip-check.
for flag in --skip-ch --skip-che --skip-chec; do
  run_checkov CHECKOV_OPTS="$flag CKV_DOCKER_3 $flag=CKV_DOCKER_4"
  expect_skip_checks "$flag" CKV_DOCKER_3,CKV_DOCKER_4
done
# --skip-c is ambiguous (--skip-cve-package) and goes to checkov as it is.
run_checkov CHECKOV_OPTS='--skip-cve-package log4j'
expect_skip_checks '--skip-cve-package' ''
has_pair --skip-cve-package log4j || fail '--skip-cve-package log4j is not passed on'

# Whitespace of any kind separates the words; extra spaces make no argument.
run_checkov CHECKOV_OPTS=$'  --skip-path   node_modules\n\t--skip-check\tCKV_DOCKER_3\n'
expect_skip_checks 'tabs and newlines' CKV_DOCKER_3
has_pair --skip-path node_modules || fail 'tabs and newlines: --skip-path node_modules is not passed on'
expect_clean_args 'tabs and newlines'

# No quote removal, glob or variable expansion.
# shellcheck disable=SC2016 # $HOME is meant literally
run_checkov CHECKOV_OPTS='--skip-path *.md --skip-path $HOME --skip-path "a'
expect_skip_checks 'no expansion' ''
has_pair --skip-path '*.md' || fail 'no expansion: *.md was expanded'
# shellcheck disable=SC2016 # $HOME is meant literally
has_pair --skip-path '$HOME' || fail 'no expansion: $HOME was expanded'
has_pair --skip-path '"a' || fail 'no expansion: the quote was removed'

# The --skip-path of checkov-skip-paths.txt and of CHECKOV_OPTS go together.
SKIP_PATHS=$'^vendor/\n\n\\.generated\\.' run_checkov CHECKOV_OPTS='--skip-path node_modules --skip-check CKV_DOCKER_3'
expect_skip_checks 'skip paths file' CKV_DOCKER_3
has_pair --skip-path '^vendor/' || fail 'skip paths file: ^vendor/ is lost'
has_pair --skip-path '\.generated\.' || fail 'skip paths file: \.generated\. is lost'
has_pair --skip-path node_modules || fail 'skip paths file: node_modules is lost'
[[ "$(count_arg --skip-path)" == 3 ]] || fail "skip paths file: expected 3 --skip-path, got $(count_arg --skip-path)"

# An empty --skip-check= adds nothing (no trailing comma, no empty check ID).
run_checkov CHECKOV_OPTS='--skip-check='
expect_skip_checks '--skip-check=' ''
[[ "${args[*]}" == "${base_args[*]}" ]] || fail "--skip-check=: checkov received: ${args[*]}"

# A --skip-check without a value (last, or before another flag) goes to checkov,
# which reports it; the next flag is not taken for a check ID.
run_checkov CHECKOV_OPTS='--skip-check CKV_DOCKER_3 --skip-check'
[[ "${args[${#args[@]} - 1]}" == --skip-check ]] || fail 'dangling --skip-check: it is not the last argument'
[[ "${args[*]}" == *"--skip-check $default_skip_checks,CKV_DOCKER_3 "* ]] ||
  fail "dangling --skip-check: the list is not merged: ${args[*]}"
run_checkov CHECKOV_OPTS='--skip-check --skip-path node_modules'
has_pair --skip-check --skip-path || fail 'flag as value: --skip-check was not passed on as it is'
[[ "${args[*]}" == *"--skip-check $default_skip_checks "* ]] || fail "flag as value: the default list changed: ${args[*]}"

# The step fails with the exit status of checkov (usage error of checkov = 2).
run_checkov STUB_EXIT=2 CHECKOV_OPTS='--skip-check'
[[ "$status" == 2 ]] || fail "checkov exit 2: the script exited $status"

printf 'run-checkov.sh: all checks passed\n'
