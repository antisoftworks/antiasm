# The verdict of the `review` check: green means a review was posted on the
# pull request (docs/repository.md). Tests: tools/review_check_test.rune.
#
# Run with -n. Inputs:
#   $issue    the pull request's top-level comments (GitHub issue comments)
#   $inline   its review comments, on lines
#   $writers  logins that may review by hand (admin or write permission)
#   $ran      "true" when the action ran the model
#   $since    when this run began, as GitHub writes times: 2026-01-31T12:00:00Z
#   $head     the pull request's head commit, all 40 characters
#
# Prints one line that starts with "ok: " or "fail: ".

# A comment of the model's, posted by this run.
def of_this_run: select(.user.login == "claude[bot]" and .created_at >= $since);

# A writer's review of this very commit: the marker line, then what was found.
def by_hand:
  select(.user.login as $who | $writers | index([$who]) != null)
  | select((.body // "" | split("\n") | map(sub("[ \t\r]+$"; ""))) as $lines
           | $lines[0] == "Reviewed by hand: " + $head and ($lines[1:] | any(. != "")));

if $ran == "true" then
  ([$issue[] | of_this_run] | length) as $top
  | ([$inline[] | of_this_run] | length) as $lined
  | if $top + $lined > 0
    then "ok: the model's review is posted (top-level comments: \($top), inline: \($lined))"
    else "fail: the model ran and posted no comment, so nothing was reviewed. Run the job again."
    end
elif [$issue[] | by_hand] | length > 0 then
  "ok: no model review ran; this commit was reviewed by hand"
else
  "fail: no model review ran (the pull request changes the review workflow, or comes from a fork). A maintainer reads it, posts a comment whose first line is `Reviewed by hand: \($head)` followed by what was found, and runs this job again."
end
