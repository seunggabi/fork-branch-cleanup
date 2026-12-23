# Fork Branch Cleanup

Your PR got merged. The branch is still in your fork. This action deletes it, across all your forks, from one repository.

## Why

GitHub's **Automatically delete head branches** setting only covers a fork when the person merging has [write access to that fork](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/managing-the-automatic-deletion-of-branches). When an upstream maintainer merges your PR, that is usually not the case, so the branch stays.

It adds up. In `apache/superset`, 540 PRs merged from June to August 2026 were written by one person, merged by another, and came from a fork that still exists. In December 2026, 438 of those branches (81%) were still there, spread over 211 of 234 contributors.

## Setup

1. Pick one repository you own, for example your profile repository.
2. Create a [fine-grained token](https://github.com/settings/personal-access-tokens/new) for your forks with **Contents: Read and write**. Save it as the `FORK_CLEANUP_TOKEN` secret.
3. Add `.github/workflows/fork-branch-cleanup.yml`:

```yaml
name: Fork branch cleanup
on:
  schedule:
    - cron: "17 3 * * 1"
  workflow_dispatch:
permissions:
  actions: read # to see whether the first full cleanup is done
jobs:
  cleanup:
    runs-on: ubuntu-latest
    steps:
      - uses: seunggabi/fork-branch-cleanup@v1
        with:
          token: ${{ secrets.FORK_CLEANUP_TOKEN }}
          lookback-days: "30"
          # dry-run: "false"
```

It only lists branches until you set `dry-run: "false"`. Check the job summary first.

The first real cleanup always checks all your merged PRs. Later runs start 30 days before the last successful one, so nothing is missed even if the schedule stops for months. The overlap gives a branch that was skipped, for example because an open PR used it, another chance. A full check repeats about every 90 days, or when you change the settings.

## Inputs

| Input | Default | Description |
|---|---|---|
| `token` | required | Token with contents write access to your forks |
| `login` | repository owner | User whose merged PRs are checked |
| `only-repo` | all forks | Limit to one fork, `owner/name` |
| `exclude` | none | Branch globs to keep, one per line |
| `lookback-days` | all | After the first full cleanup, only check PRs merged since N days before the last successful run. Needs `actions: read` |
| `require-setting` | `"false"` | Set to `"true"` to skip forks that have not enabled "Automatically delete head branches", with a notice linking to the setting |
| `dry-run` | `"true"` | Set to `"false"` to delete |

## For upstream projects

Contributors' forks inherit your workflows, so you can offer this to all of them. It runs in each fork with that fork's own token and does nothing in your repository:

```yaml
name: Fork branch cleanup
on:
  push:
    branches: [main] # your default branch
permissions: {}
jobs:
  cleanup:
    if: github.event.repository.fork
    runs-on: ubuntu-latest
    permissions:
      contents: write
      pull-requests: read
    steps:
      - uses: seunggabi/fork-branch-cleanup@v1
        with:
          token: ${{ github.token }}
          only-repo: ${{ github.repository }}
          require-setting: "true" # only forks that opted in
          dry-run: "false"
```

It runs when a contributor syncs their fork, if Actions is enabled there.

## What it never deletes

- A branch with commits that were not in the merged PR
- The default branch, or a branch with a branch protection rule
- The head or base of an open PR
- Anything in archived repositories, non-forks, or forks you do not own

Merges are detected from the PR, so squash and rebase merges work. The delete is conditional on the commit, so GitHub should refuse it if someone pushes after the check.

## Restore

Every deleted branch is logged with a command that recreates it:

```sh
gh api repos/OWNER/REPO/git/refs -f ref=refs/heads/BRANCH -f sha=SHA
```

## Run locally

```sh
./cleanup.sh                 # list
DRY_RUN=false ./cleanup.sh   # delete
```

Needs `gh` and `jq`.
