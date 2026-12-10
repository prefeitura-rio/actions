# How Quality-Gate Itself Is Tested

Quality-gate is tested at several levels so that clean projects remain green,
real violations are rejected, and failures explain what needs to be fixed.

## Local Portable Tests

The provider-neutral contract is tested without GitHub environment variables:

```bash
bash quality-gate/tests/scripts/test-portable.sh
```

These tests cover language detection, invalid checks, TypeScript framework and
package-manager metadata, shared error collection, summary rendering, and the
invocation contract of every language entrypoint. For Go they also cover the
golangci-lint version a project pins (`.golangci-lint-version`,
`.tool-versions`, `go.mod`, the default, an invalid pin), the cache keys,
restore keys and directories of each check, and the golangci-lint installation
of `app:lint` with stubbed `go`, `uname` and `curl`: the `go install` fallback
when the release binary does not support the project Go version or the version
has no pinned checksum, and a corrupted release archive. The GitHub workflow remains
responsible for adapter behavior and fixture coverage, including setup actions,
action outputs, error relay, and friendly summary-name behavior.

## What Is Tested and Why

The organization structural rules are tested with small valid and invalid code
examples. Valid examples must not be flagged, while invalid examples must be
flagged. This protects the rules from silently changing behavior when a rule,
parser, or ast-grep version changes.

The action is run against clean and deliberately broken fixture projects for
each supported language and quality check. Language fixtures live beside their
action in `quality-gate/go/fixtures/`, `quality-gate/python/fixtures/`, and
`quality-gate/typescript/fixtures/`. The TypeScript fixtures include plain
TypeScript, Next.js, Vue, and Nuxt projects. Shared detection and validation
fixtures remain in `quality-gate/fixtures/error/`. Clean fixtures prove that valid code
is accepted. Broken fixtures prove that formatting, lint, structural lint,
typecheck, and test failures are detected. This tests the complete action path,
including language detection, dispatch from the root action, language-specific
action setup, configuration precedence, strict organization fallbacks, React,
Next.js, Vue, and Nuxt framework detection, Vue SFC handling, and the quality
command, rather than only isolated shell conditions.

Python coverage policy fixtures additionally verify that a project without an
explicit threshold fails below the organization default of 80%, while
`pyproject.toml`, `.coveragerc`, `.coveragerc.toml`, `setup.cfg`, `tox.ini`,
and `COVERAGE_RCFILE` overrides are respected. The release script tests also
verify that abbreviated commit SHAs
are normalized and that a failed stale-target publication cleans up locally
created tags so a retry in the same checkout remains safe.

The passing Next.js fixture uses the existing project-script path for route-aware
typechecking with `next typegen && tsc --noEmit`. This keeps route type generation
opt-in while the action's generic TypeScript fallback remains `tsc --noEmit`.

Defensive error scenarios are tested separately. They cover invalid check
names, unsupported projects, missing TypeScript lockfiles, corrupted tool
downloads, and language override validation. The tests check both that the
action fails and that the reported message is exact. This keeps configuration
errors actionable instead of reducing them to an unexplained exit code.

Typecheck and format failures use a compact diagnostic template. Tool output
and hints are copied dynamically, while the action supplies only the section
labels. Setup output, download progress, complete formatting diffs, and the
generic recent-output fallback are not included in these summaries. Structural
lint retains its recent-output fallback, but renders the command failure and
ast-grep output in separate fenced sections.

Multi-language detection is tested with `detect-only` checks on single-language
and polyglot directories, verifying that the correct JSON array is output.
Language override validation is tested by requesting a language that doesn't
match the project's markers (rejected) and by requesting the correct language
(explicit override accepted).

## Test jobs overview

| Job | What it tests |
|-----|---------------|
| `reusable-workflow` | End-to-end smoke test of the reusable workflow on a Go project |
| `detect-summary` | End-to-end detect-only action output and `GITHUB_STEP_SUMMARY` layout for single, multiple, and unsupported-language projects |
| `ast-grep-rules` | ast-grep rule correctness for Go, Python, TypeScript |
| `portable-scripts` | Provider-neutral shell and Node entrypoint contracts without GitHub variables |
| `release-scripts` | Release version calculation, atomic tag publication and floating tag contracts, and the outputs that the steps of `version-autobump.yml` write to `$GITHUB_OUTPUT`: the `tag`, `latest_tag` and `has_tag` of the version step (first release `v1.0.0` without a `v<X.Y.Z>` tag, `-rc.<run_number>` off `main`, thousands of tags) and the `skip` of the diff guard |
| `provenance-scripts` | SLSA provenance scripts with a stubbed `cosign`: predicate format on GitHub and GitLab, `gcpkms://` key normalization, builder and source mismatch rejection, and the federated ADC file, without cloud credentials; image scanner scripts with stubbed `curl`, `cosign`, `syft` and `grype`: pinned download checksums and signature verification, install into a new `SCANNER_BIN` off `PATH`, `build-and-release.yml` installing into `runner.temp` and adding it to `GITHUB_PATH`, SBOM and grype arguments, failure propagation and DefectDojo reimport only on the default branch, without network |
| `sast-scripts` | `sast/scripts/normalize-ignores.sh`: priority of the source file among `.semgrepignore`, `sonar-project.properties` and `.checkov.yaml`, extraction of each format, files left untouched, `checkov-skip-paths.txt`, and the glob to checkov regex translation in both directions (round trips); `summary.sh` with a stubbed `curl`: scanner tables in the step summary, DefectDojo reimport only on the default branch, and the `break_on` gate over grype and opengrep severities (checkov report-only), without network; the DefectDojo upload of `run-vulnerability-scan.sh` with stubbed `syft`, `grype` and `curl`, and both upload scripts sending `curl` through `DD_PROXY` (the SOCKS5 proxy of a userspace tailscaled) when it is set; `sast/action.yml` skips `Tailscale connect` (with a `::notice::`) when `ts_oauth_client_id` or `ts_oauth_secret` is empty, as in Dependabot runs, and wires `ts_networking` into `tailscaled-args` and `DD_PROXY`; `tailscale-networking.sh` picks the kernel TUN device when `/dev/net/tun` opens and `CAP_NET_ADMIN` is in the bounding set, userspace networking otherwise (fake device and status file); `pick-python.sh` keeps the `python3` on `PATH` when it creates a venv and asks `setup-python` for 3.12 otherwise, and turns the pip cache of `setup-python` on only when a `requirements.txt` or `pyproject.toml` of the workspace matches its default `cache-dependency-path` (a Node repository has neither), and the scanner steps run under `C.UTF-8`; the reusable workflow `.github/workflows/sast.yml` passes every active secret it declares (`dd_token`, `ts_tags`, `ts_oauth_client_id`, `ts_oauth_secret`) to the `sast` action; `run-opengrep.sh` (stubbed `opengrep`) scans `p/default` and `opengrep-rules/` and excludes the `p/default` rule `github-actions-mutable-action-tag`; `run-checkov.sh` (stubbed `checkov`) splits `checkov_opts` into one argument per word, including the example of the input description, and merges every `--skip-check` of it (`--skip-check V`, `--skip-check=V`, argparse abbreviations) into the single `--skip-check` argument that carries the default list, because checkov 3.3.8 splits a `--skip-check` on commas only when it is the only one; with the pinned `opengrep` installed, its replacement `ci-github-actions-mutable-action-tag` flags every mutable step `uses:` except `prefeitura-rio/actions` |
| `cli-package` | Ruff format and lint, basedpyright, and pytest for the `quality-gate` Python package in `cli/` |
| `ai-review-action` | `ai-review` action against a local OpenAI-compatible stub: failing finding with location and suggestion, `fail-on: never`, missing styleguide, missing API key, rejected API key, and review limited to the files changed since `base-ref` |
| `go` | All 5 checks (format, lint, strlint, typecheck, test) pass/fail for Go |
| `python` | All 5 checks (format, lint, strlint, typecheck, test) pass/fail for Python |
| `python-coverage` | Organization coverage default and Python project overrides |
| `typescript` | All 5 checks pass/fail for TypeScript, Next.js, Vue, and Nuxt fixtures, including framework-aware summary names |
| `error-invalid-check` | Invalid check names are rejected with exact error message |
| `setup-py-success` | `setup.py`-only project is accepted as Python |
| `detect-single-language` | `detect-only` returns correct JSON for Go, Python, TypeScript, Next.js, Vue, and Nuxt |
| `detect-multi-language` | `detect-only` returns all 3 languages for polyglot directory |
| `detect-no-language` | `detect-only` fails on empty directory |
| `language-override-rejected` | Explicit `language` input is validated against detected markers |
| `language-override-accepted` | Explicit `language` input works when it matches |
| `repo-local-rules` | Repository-local ast-grep rules are detected and enforced |
| `unrelated-rules-dir` | A root `rules/` without an ast-grep project configuration is ignored and `.quality-gate/` rules still run |
| `mandatory-policy-rules` | Mandatory org rules (no-panic, no-eval, etc.) fail on violations |
| `polyglot-project-paths` | Polyglot subdirectories route to correct language action |
| `error-no-language` | Empty directory fails with expected error |
| `error-ts-no-lockfile` | TypeScript without lockfile fails with expected error |
| `error-py-no-lockfile` | Python typecheck without `uv.lock` fails with a lockfile diagnostic |
| `error-ts-no-tsconfig` | package.json without tsconfig.json fails (not detected as TypeScript) |
| `error-gofumpt-sha-mismatch` | Corrupted gofumpt download triggers sha256 error + cleanup |
| `error-ast-grep-sha-mismatch` | Corrupted ast-grep download triggers sha256 error + cleanup |
| `error-golangci-lint-sha-mismatch` | Corrupted golangci-lint release archive triggers a structured sha256 error + cleanup |
| `go-cache` | `app:lint` restores the build cache that `app:typecheck` saved and the golangci-lint cache it saved (`cache-save: always`) |
| `error-multi-language-no-override` | Normal check fails on multi-language directory without explicit override |
| `repo-rule-precedence` | Root `sgconfig.yaml` takes precedence over `.quality-gate/sgconfig.yaml` |

The Python typecheck matrix uses the passing fixture to exercise project
`[tool.basedpyright]` configuration and `typecheck-fail` to exercise the
organization `pyrightconfig.json` fallback.

## How to Read a Failure

For the quality checks, a failure identifies the language, check, and fixture
that produced it. Error-path failures also show the expected and actual error
message. Formatter failure assertions verify that the error output identifies
the formatter, affected files, structured remediation section, and local
remediation command; complete diffs remain in the job log. Separate assertions
verify friendly summary names. The final totals show whether the complete suite
passed or whether one or more checks require investigation.

## Summary Format

The action writes a summary block to `GITHUB_STEP_SUMMARY`. Typecheck and format
failures use the same structured error layout. The format distinguishes
standard invocations from expected-failure test invocations:

**Standard invocation (production or passing fixture):**

```text
### Quality Gate: Format (Python)

Outcome: success
Error:
None
```

**Detect invocation with multiple languages:**

```text
### Quality Gate: Detect Language

Outcome: success
Error: None
Languages Detected:
- Go
- Python
- TypeScript
```

Detect summaries render one list item for a single language, one item per
language for multiple languages, and `Languages Detected: None` when no
supported language is detected. In the last case, the outcome is failure and
the existing detection error is included after `Error:`.

**Expected-failure test invocation:**

````text
### Quality Gate: Format (Python)

Outcome: failure

Error:
```text
<diagnostic output provided by the formatter or setup tool>
```

How to fix it:
```text
<tool-provided remediation command>
```

## Test

Test scenario: expected failure
Outcome: failure
Expected outcome: failure
````

The `## Test` section appears only when `expected-failure: true` is passed to
the action. It signals that the failure is intentional and was asserted by the
test job. In production workflows, this input is omitted and the summary remains
a simple pass/fail report.

**Lint failure invocation:**

````text
### Quality Gate: Lint (Python)

Outcome: failure

Error:
```text
<bounded lint diagnostic output>
```
````

Lint summaries use the same structured error block as format and typecheck
summaries. They do not include `Recent output`; complete diagnostics remain in
the failed job logs.

**Structural-lint failure invocation:**

````text
### Quality Gate: Structural Lint (Python)

Outcome: failure

Error:
```text
Command failed (exit 1): <quality-gate command>
```

Recent output:
```text
<bounded ast-grep output>
```
````

Structural-lint summaries preserve ast-grep's native source excerpts and rule
messages. The command failure and recent output are fenced separately so
Markdown punctuation in diagnostics does not alter the summary layout.
