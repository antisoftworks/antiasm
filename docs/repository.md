# The repository's rules

## main

`main` is protected on GitHub. Administrators are bound by the same rules.

- A change reaches `main` only through a pull request.
- The checks `windows-x64` (CI) and `review` (the Claude review) must succeed.
- Force pushes and deleting the branch are refused.

## The review check

A green `review` check means a review was posted on the pull request (D16).

- When the model ran, the check passes only if that run posted a top-level or an inline comment. When it posted nothing, run the job again.
- No model runs on a pull request that changes the review workflow (the action refuses a workflow that differs from `main`'s) or that comes from a fork. The check fails until someone with write access reads the change, posts a top-level comment and runs the job again. The comment's first line is exactly this, with the head commit's 40 characters, and what was found follows it:

```
Reviewed by hand: <head commit>
```

- A new commit needs a new review.

The verdict is `.github/review-check.jq`, which the workflow reads from the base branch; its tests: `rune tools/review_check_test.rune [FILTER]`. A pull request from a fork or one that changes the workflow can change the check itself, so the maintainer reads the workflow's difference first.

No approving review is required: merging is the maintainer's act, after the review's findings are answered.

Read the protection back with:

```
gh api repos/antisoftworks/antiasm/branches/main/protection
```

## Mirror

A second copy of the repository can be kept by fetching. It never pushes back, and pushes into it are refused.

```
rune tools/mirror.rune https://github.com/antisoftworks/antiasm.git DIR
```

Each run makes the branches and tags in `DIR` equal to GitHub's. Run it from a timer to keep the copy current.

Tests of the script: `rune tools/mirror_test.rune [FILTER]`.
