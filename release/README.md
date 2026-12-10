# Release Toolkit

This directory contains provider-neutral release scripts.

The scripts use Git repositories and explicit command-line arguments. They do
not read GitHub, GitLab, runner, or CI-provider environment variables.

## Scripts

| Script | Purpose |
|---|---|
| `scripts/calculate-version.sh` | Calculate the next stable semantic version. |
| `scripts/validate-target.sh` | Confirm that a target commit is still the release branch tip. |
| `scripts/publish-tags.sh` | Create an immutable version tag and update a floating tag. |
| `scripts/move-floating-tag.sh` | Move a floating tag to the release branch tip without a version tag. |

Scripts emit `key=value` records on stdout and diagnostics on stderr. A CI
provider adapter can map those records to its native outputs.

## GitHub Reusable Workflow

Repositories in the organization can call the reusable workflow while keeping
the release behavior in this portable toolkit:

```yaml
permissions:
  contents: write

jobs:
  release:
    uses: prefeitura-rio/actions/.github/workflows/release.yml@<workflow-sha>
    with:
      release_branch: main
      target_sha: ${{ github.sha }}
      toolkit_ref: <toolkit-sha>
      floating_tag: my-app-latest
      tag_prefix: my-app-v
      bump: patch
```

Both `<workflow-sha>` and `<toolkit-sha>` must be immutable commit SHAs. The
workflow checks out the calling repository for tagging and checks out the
central toolkit at `toolkit_ref` for executing the scripts. The caller's
`GITHUB_TOKEN` needs `contents: write` to create and update tags. Use a
component-specific `tag_prefix` and `floating_tag` when a repository contains
more than one releasable action or application.

The reusable workflow can optionally verify a required workflow for the exact
target commit before releasing:

```yaml
      require_workflow_gate: true
      required_workflow: Quality Gate Tests
```

When enabled, it queries GitHub Actions directly and does not require the
calling repository to copy or checkout the gate scripts.

Floating tags are annotated after a successful atomic publication. Their tag
message identifies the immutable version they point to, for example:

```text
Latest release: my-app-v1.1.0
```

`move-floating-tag.sh` pushes the floating tag atomically with a lease on the
release branch: if the branch tip is no longer the target commit, the push is
rejected and the floating tag stays where it was. It refuses tag names that
end in a semantic version, so it never moves an immutable version tag.

### Release App credentials and the `environment` input

By default the release job pushes tags with the caller's `GITHUB_TOKEN`. A
repository whose tags are protected by a ruleset can instead let a GitHub App
publish them, by forwarding two secrets:

```yaml
jobs:
  release:
    uses: prefeitura-rio/actions/.github/workflows/release.yml@<workflow-sha>
    with:
      release_branch: master
      target_sha: ${{ github.sha }}
      toolkit_ref: <toolkit-sha>
      environment: quality-gate-release      # optional, see below
    secrets:
      QUALITY_GATE_RELEASE_APP_ID: ${{ secrets.QUALITY_GATE_RELEASE_APP_ID }}
      QUALITY_GATE_RELEASE_APP_PRIVATE_KEY: ${{ secrets.QUALITY_GATE_RELEASE_APP_PRIVATE_KEY }}
```

The App token is created first and put in the target remote before anything
talks to it, so private repositories work too. It is scoped to the `flakes`
repository, so this path only releases `prefeitura-rio/flakes`; other callers do
not forward the secrets and use `GITHUB_TOKEN`.

**Keeping the secrets away from other branches.** A secret stored at repository
level is readable by a workflow on any branch with write access. Store the two
secrets in an Environment instead and pass its name in `environment`: only the
release job runs in it, so only it can read them. A calling job cannot declare
`environment:` itself, which is why the name is an input. The caller still
forwards the secrets by name, as above (GitHub resolves the Environment's value
for a job that runs in it; see
[Reuse workflows](https://docs.github.com/en/actions/how-tos/reuse-automations/reuse-workflows)).

| `environment` | Credentials | Result |
| --- | --- | --- |
| empty | none | `GITHUB_TOKEN` is used |
| empty or set | both | the App token is used |
| empty or set | only one of the two | the job fails |
| set | none | the job fails: they were not found in that Environment |

The protection is the Environment's configuration, not this workflow. Its
branch rule is evaluated against the ref of the workflow that called this one,
and `release_branch` and `target_sha` are chosen by the caller, so restrict the
Environment to the release branch, turn off the administrator bypass and, where
a second pair of eyes is wanted, require reviewers. Inside the job the private
key is readable only by the step that checks it and the step that creates the
token; it is not exported to the toolkit scripts.

## Repository Release (`latest` and `v<X.Y.Z>`)

The **Actions Release** workflow (`.github/workflows/actions-release.yml`)
publishes repository-wide tags for this repository:

- On every push to `master`, the `Update latest tag` job moves `latest` to the
  pushed commit, unless `master` has already moved on (a newer push updates it).
- Run **Actions Release** from the Actions tab to publish a stable `v<X.Y.Z>`
  tag: choose the bump and, optionally, the full commit SHA (empty releases the
  current tip of `master`). The first release is `v1.0.0`. The target must
  still be the tip of `master`; `latest` then points to the new version.

No `v<X.Y.Z>` tag exists until the first **Actions Release** run. Until then,
roll a consumer back by pinning it to the full SHA of a previous commit of
`master`; once a `v<X.Y.Z>` is published, pin it to a previous `v<X.Y.Z>` tag.

## Quality Gate Releases

The legacy `quality-gate-v<X.Y.Z>` tags no longer exist in
`prefeitura-rio/actions`; only the legacy `quality-gate-latest` tag remains,
frozen for existing consumers. The archived **Quality Gate Release** and
**Manual Quality Gate Release** workflows here no longer publish or move those
tags, even if dispatched manually.

New Quality Gate releases come from the [Quality Gate Release workflow in
`prefeitura-rio/flakes`](https://github.com/prefeitura-rio/flakes/actions/workflows/quality-gate-release.yml).
That workflow is separate from [Actions Release](#repository-release-latest-and-vxyz),
which publishes only this repository's `latest` and `v<X.Y.Z>` tags.

## Contract Tests

Run the contract tests with:

```bash
bash release/tests/test-version.sh
bash release/tests/test-publish-tags.sh
bash release/tests/test-move-floating-tag.sh
bash release/tests/test-release-workflow.sh   # needs yq
```
