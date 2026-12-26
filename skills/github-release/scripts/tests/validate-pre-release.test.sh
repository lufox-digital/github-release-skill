#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: Lufox Digital GmbH
# Self-test for the "CI checks passing" item of validate-pre-release.sh.
#
# The check used to ask `gh run list --limit 1` for the newest run of any
# workflow on any branch, so a green run on a feature branch passed the gate
# for a `main` whose own CI was red. It must grade the runs of the commit that
# is about to be tagged (HEAD) on the branch the script runs on and in that
# branch's merge queue, and all of them, not only the newest. A failed run
# counts until a later run of the same workflow succeeds.
#
# `gh` is stubbed. Like gh, `run list` honours --branch, --commit and --limit
# and applies the --jq filter with real jq, so a lookup that does not pin the
# commit sees the foreign runs, newest first.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../validate-pre-release.sh"
fail=0

check() { # check <name> <expected-substring> <actual>
  case "$3" in
    *"$2"*) printf 'ok   - %s\n' "$1" ;;
    *) printf 'FAIL - %s\n       expected to contain: [%s]\n       actual:   [%s]\n' "$1" "$2" "$3"; fail=1 ;;
  esac
}

jq_path=$(command -v jq 2>/dev/null) || { echo "SKIP - jq not installed"; exit 0; }
git_path=$(command -v git 2>/dev/null) || { echo "SKIP - git not installed"; exit 0; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/repo"
ln -sf "$jq_path" "$work/bin/jq"
ln -sf "$git_path" "$work/bin/git"

git -C "$work/repo" init -q -b main
git -C "$work/repo" -c user.name=t -c user.email=t@example.invalid \
  commit -q --allow-empty -m init
head_sha=$(git -C "$work/repo" rev-parse HEAD)

cat >"$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
# STUB_RUNS: JSON array of runs, newest first. STUB_FAIL=1: the lookup fails.
# STUB_JOBS: object of run id to an array of jobs, read by "gh run view <id>".
if [ "$1 $2" = "run view" ]; then
  id="$3"; shift 3
  while [ $# -gt 0 ]; do case "$1" in -q|--jq) filter="$2"; shift 2 ;; *) shift ;; esac; done
  printf '%s' "$STUB_JOBS" | jq -e --arg i "$id" 'has($i)' >/dev/null || exit 1
  printf '%s' "$STUB_JOBS" | jq --arg i "$id" '{jobs: .[$i]}' | jq -r "$filter"
  exit
fi
[ "$1 $2" = "run list" ] || exit 1
[ -n "${STUB_FAIL:-}" ] && { echo "HTTP 502" >&2; exit 1; }
branch=""; commit=""; limit=20; filter="."; shift 2
while [ $# -gt 0 ]; do
  case "$1" in
    -b|--branch) branch="$2"; shift 2 ;;
    -c|--commit) commit="$2"; shift 2 ;;
    -L|--limit)  limit="$2"; shift 2 ;;
    -q|--jq)     filter="$2"; shift 2 ;;
    *)           shift ;;
  esac
done
printf '%s' "$STUB_RUNS" | jq -c --arg b "$branch" --arg c "$commit" --argjson n "$limit" \
  '[.[] | select(($b == "" or .headBranch == $b) and ($c == "" or .headSha == $c))][:$n]' \
  | jq -r "$filter"
STUB
chmod +x "$work/bin/gh"

# Run 9 failed in the job "test"; run 10 ran it again with success.
jobs='{"9":[{"name":"test","conclusion":"failure"},{"name":"lint","conclusion":"success"}],
       "10":[{"name":"test","conclusion":"success"},{"name":"lint","conclusion":"skipped"}]}'

# run_ci <runs-json> [STUB_FAIL] [STUB_JOBS] — prints the script's CI line.
# OPTIONS holds arguments for the script.
OPTIONS=()
run_ci() {
  (cd "$work/repo" && env -i PATH="$work/bin:/usr/bin:/bin" HOME="$work" \
     STUB_RUNS="$1" STUB_FAIL="${2:-}" STUB_JOBS="${3:-$jobs}" bash --noprofile --norc "$SCRIPT" "${OPTIONS[@]}" 2>&1) \
    | grep 'CI checks passing'
}

run() { # run <branch> <sha> <workflow> <status> <conclusion> [hour]
  printf '{"headBranch":"%s","headSha":"%s","workflowName":"%s","status":"%s","conclusion":"%s","startedAt":"2026-12-01T%s:00:00Z","workflowDatabaseId":%s,"databaseId":%s}' \
    "${@:1:5}" "${6:-10}" "$(cksum <<<"$3" | cut -d' ' -f1)" "$((10#${6:-10}))"
}

# The real shape: a feature branch finished green after main's CI went red.
feature=$(run feature/x 1111111111111111111111111111111111111111 CI completed success)
main_red=$(run main "$head_sha" CI completed failure)
main_ok=$(run main "$head_sha" Lint completed success)
check "a green run on another branch does not pass a red main" \
  "FAIL  CI checks passing" "$(run_ci "[$feature,$main_ok,$main_red]")"

# Every run of the commit counts, not only the newest: Lint is newer and green.
check "a red workflow behind a newer green one still fails" \
  "CI=failure" "$(run_ci "[$main_ok,$main_red]")"

# An older commit on main does not stand in for HEAD.
old_ok=$(run main 2222222222222222222222222222222222222222 CI completed success)
check "a green older commit does not pass HEAD" \
  "FAIL  CI checks passing (no workflow runs for ${head_sha:0:7} on main" "$(run_ci "[$old_ok]")"

check "all runs of HEAD green passes" \
  "PASS  CI checks passing" "$(run_ci "[$feature,$main_ok,$(run main "$head_sha" CI completed success)]")"

check "a run still in progress is not a pass" \
  "FAIL  CI checks passing (1 of 2 run(s) for ${head_sha:0:7} on main not finished: CI)" "$(run_ci "[$main_ok,$(run main "$head_sha" CI in_progress '')]")"

# A list that fills the query limit may hide a red run beyond it.
many=$(run main "$head_sha" CI completed success)
for _ in $(seq 2 500); do many="$many,$(run main "$head_sha" CI completed success)"; done
check "a run list cut at the limit is not a pass" \
  "may be truncated" "$(run_ci "[$many,$main_red]")"

# The merge queue runs the commit on its own branch, before the push to main.
queue=gh-readonly-queue/main/pr-7-3333333333333333333333333333333333333333
queue_red=$(run "$queue" "$head_sha" CI completed failure 09)
queue_ok=$(run "$queue" "$head_sha" CI completed success 09)
push_skipped=$(run main "$head_sha" CI completed skipped)
check "a failed queue run fails although the push run skipped" \
  "FAIL  CI checks passing (${head_sha:0:7} on main: CI=failure)" "$(run_ci "[$push_skipped,$queue_red]")"
check "a green queue run with a skipped push run passes" \
  "PASS  CI checks passing (2 run(s)" "$(run_ci "[$push_skipped,$queue_ok]")"
check "a queue run in progress is not a pass" \
  "FAIL  CI checks passing (1 of 2" \
  "$(run_ci "[$push_skipped,$(run "$queue" "$head_sha" CI in_progress '' 09)]")"

# Only a later success of the same workflow clears a failure.
push_ok=$(run main "$head_sha" CI completed success)
check "a later green run of the same workflow clears the failure" \
  "PASS  CI checks passing" "$(run_ci "[$push_ok,$queue_red]")"
check "a later green run that skipped the failed job does not clear it" \
  "FAIL  CI checks passing (${head_sha:0:7} on main: test=failed, then not run again)" \
  "$(run_ci "[$push_ok,$queue_red]" "" '{"9":[{"name":"test","conclusion":"failure"}],"10":[{"name":"test","conclusion":"skipped"},{"name":"lint","conclusion":"success"}]}')"
check "a later green run without the failed job does not clear it" \
  "test=failed, then not run again" \
  "$(run_ci "[$push_ok,$queue_red]" "" '{"9":[{"name":"test","conclusion":"failure"}],"10":[{"name":"lint","conclusion":"success"}]}')"
later_ok=$(run main "$head_sha" CI completed success 11)
check "a success of the job in any later run clears it" \
  "PASS  CI checks passing" \
  "$(run_ci "[$later_ok,$push_ok,$queue_red]" "" '{"9":[{"name":"test","conclusion":"failure"}],"10":[{"name":"test","conclusion":"success"}],"11":[{"name":"test","conclusion":"skipped"}]}')"
check "a run that failed before any job started is not a pass" \
  "WARN  CI checks passing (failed run 9 names no failed job" \
  "$(run_ci "[$push_ok,$queue_red]" "" '{"9":[],"10":[{"name":"test","conclusion":"success"}]}')"
check "a run without a failed job does not hide an unfinished run" \
  "FAIL  CI checks passing (1 of 3 run(s) for ${head_sha:0:7} on main not finished: Verification)" \
  "$(run_ci "[$(run main "$head_sha" Verification in_progress ''),$push_ok,$queue_red]" "" '{"9":[],"10":[{"name":"test","conclusion":"success"}]}')"
check "a later run that cannot be read is not a pass" \
  "WARN  CI checks passing" \
  "$(run_ci "[$push_ok,$queue_red]" "" '{"9":[{"name":"test","conclusion":"failure"}]}')"
check "jobs that cannot be read are not a pass" \
  "WARN  CI checks passing (failed run 9" "$(run_ci "[$push_ok,$queue_red]" "" '{}')"
check "a later green run of another workflow does not" \
  "CI=failure" "$(run_ci "[$main_ok,$queue_red]")"
check "an earlier green run does not clear a later failure" \
  "CI=failure" "$(run_ci "[$main_red,$queue_ok]")"
check "a workflow that failed twice is named once" \
  "(${head_sha:0:7} on main: CI=failure)" "$(run_ci "[$main_red,$queue_red]")"

# Runs of a tag, or of another branch's queue, neither count nor clear.
tag_red=$(run v1.2.3 "$head_sha" Release completed failure)
tag_ok=$(run v1.2.3 "$head_sha" CI completed success 11)
other_queue_red=$(run gh-readonly-queue/main-2/pr-8-4444444444444444444444444444444444444444 \
  "$head_sha" CI completed failure 09)
check "a failed push run of a tag on HEAD does not count" \
  "PASS  CI checks passing (1 run(s)" "$(run_ci "[$tag_red,$main_ok]")"
check "a failed run in the queue of another branch does not count" \
  "PASS  CI checks passing (1 run(s)" "$(run_ci "[$main_ok,$other_queue_red]")"
check "a later green run of a tag does not clear a failure" \
  "CI=failure" "$(run_ci "[$tag_ok,$main_red]")"

# The limit applies to the fetched list, before other branches are left out.
check "a list cut at the limit is not a pass when some runs are left out" \
  "may be truncated" "$(run_ci "[$tag_ok,$many]")"

# A failed lookup must not read as "there are no runs".
check "a failed lookup says so" \
  "WARN  CI checks passing (run lookup failed" "$(run_ci "[$main_ok]" 1)"

# Directly before the tag nothing about the runs may stay unknown.
OPTIONS=(--before-tag v1.15.0)
check "a failed lookup fails before the tag" \
  "FAIL  CI checks passing (run lookup failed" "$(run_ci "[$main_ok]" 1)"
check "a list cut at the limit fails before the tag" \
  "FAIL  CI checks passing (500 run(s)" "$(run_ci "[$many]")"
check "a run that failed before any job started, then a success, only warns before the tag" \
  "WARN  CI checks passing (failed run 9 names no failed job" \
  "$(run_ci "[$push_ok,$queue_red]" "" '{"9":[],"10":[{"name":"test","conclusion":"success"}]}')"
check "jobs that cannot be read fail before the tag" \
  "FAIL  CI checks passing (failed run 9: its jobs" "$(run_ci "[$push_ok,$queue_red]" "" '{}')"
check "green runs pass before the tag" \
  "PASS  CI checks passing" "$(run_ci "[$main_ok]")"
OPTIONS=()

# The branch that gets the tag may have another name, such as a maintenance branch.
git -C "$work/repo" checkout -q -b 13.4
OPTIONS=(--before-tag 1.15.0)
check "missing runs fail before the tag on every branch" \
  "FAIL  CI checks passing (no workflow runs for ${head_sha:0:7} on 13.4" "$(run_ci "[$main_ok]")"
check "unfinished runs fail before the tag on every branch" \
  "FAIL  CI checks passing (1 of 1" "$(run_ci "[$(run 13.4 "$head_sha" CI queued '')]")"
OPTIONS=()

# A release branch waits for its runs in the pull request, so they only warn.
git -C "$work/repo" checkout -q -b release/v1.15.0
check "missing runs of a release branch warn" \
  "WARN  CI checks passing (no workflow runs" "$(run_ci "[$main_ok]")"
check "unfinished runs of a release branch warn and are named" \
  "WARN  CI checks passing (2 of 2 run(s) for ${head_sha:0:7} on release/v1.15.0 not finished: CI, Verification)" \
  "$(run_ci "[$(run release/v1.15.0 "$head_sha" Verification in_progress ''),$(run release/v1.15.0 "$head_sha" CI queued '')]")"

exit "$fail"
