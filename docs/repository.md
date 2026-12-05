# The repository's rules

## main

`main` is protected on GitHub. Administrators are bound by the same rules.

- A change reaches `main` only through a pull request.
- The checks `windows-x64` (CI) and `review` (the Claude review) must succeed.
- Force pushes and deleting the branch are refused.

The `review` check fails when the model ran and posted no comment. A pull request that changes the review workflow gets no model review (the action refuses a workflow that differs from `main`'s), so the maintainer reads it.

No approving review is required: merging is the maintainer's act, after the review's findings are answered. The review does not run on pull requests from forks, and GitHub counts a skipped check as passed, so the maintainer reads those changes before merging.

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
