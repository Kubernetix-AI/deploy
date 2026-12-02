#!/usr/bin/env bash
# e2e-dispatch.sh: run the e2e workflow's two deploys of one commit, the
# build path and then the image path, as runs of their own, and wait for them.
#
# Each path needs its own workflow run. kx gives every deploy in one GitHub
# Actions run the same idempotency key, so a second deploy in the same run
# would only report the first. kx also never deploys from a pull_request
# run. So this script starts each path as a workflow_dispatch run of
# .github/workflows/e2e.yml on REF, finds it by its name, checks that it
# tests SHA, and waits for it. A run that GitHub cancels (it keeps only one
# run waiting for the shared app) is started again, up to 3 times. Once the
# build path's run has completed, it checks the version tag in that run's
# deploy job log (scripts/e2e-version-tag.sh check): GitHub serves a job's
# log only after its whole run has completed, so the run can't check it.
#
# Environment:
#   GH_TOKEN     a token that can start workflow runs and read their logs
#                (actions: write)
#   REPO         owner/name of this repository
#   REF          the branch or tag to run on
#   SHA          the commit REF must be at
#   REQUEST      an ID for this request, unique per run (run ID.attempt)
#   ACTION_REF   optional: deploy with this published ref of the Action
#                (the post-publish smoke) instead of the commit's own code
# Prints PASS or FAIL for each path; exits 1 if one failed, 2 on bad input.
set -uo pipefail

WORKFLOW="${E2E_WORKFLOW:-e2e.yml}"
POLL="${E2E_POLL_SECONDS:-15}"
FIND_TRIES="${E2E_FIND_TRIES:-40}"
WAIT_TRIES="${E2E_WAIT_TRIES:-180}"
RETRIES=3

for v in REPO REF SHA REQUEST; do
  if [ -z "${!v:-}" ]; then
    echo "e2e-dispatch: $v is empty" >&2
    exit 2
  fi
done
ACTION_REF="${ACTION_REF:-}"
REQUEST="${REQUEST:?}"

# run_path PATH: start PATH's run and wait for it; 0 when it passed.
run_path() {
  local path="$1" try request title id run sha status conclusion url i
  for ((try = 1; try <= RETRIES; try++)); do
    request="$REQUEST.$path.$try"
    title="E2E $path path ($request)"
    local args=(workflow run "$WORKFLOW" --repo "$REPO" --ref "$REF" -f "path=$path" -f "request=$request")
    [ -z "$ACTION_REF" ] || args+=(-f "action-ref=$ACTION_REF")
    if ! gh "${args[@]}"; then
      echo "FAIL $path path: couldn't start the run (gh workflow run failed)"
      return 1
    fi

    id=""
    for ((i = 1; i <= FIND_TRIES; i++)); do
      run="$(gh run list --repo "$REPO" --workflow "$WORKFLOW" --event workflow_dispatch --limit 100 \
        --json databaseId,displayTitle,headSha,url |
        jq -c --arg t "$title" 'first(.[] | select(.displayTitle == $t)) // empty' 2>/dev/null)"
      if [ -n "$run" ]; then
        id="$(jq -r .databaseId <<<"$run")"
        sha="$(jq -r .headSha <<<"$run")"
        url="$(jq -r .url <<<"$run")"
        break
      fi
      sleep "$POLL"
    done
    if [ -z "$id" ]; then
      echo "FAIL $path path: GitHub didn't show the run \"$title\" it was asked to start"
      return 1
    fi
    echo "Started the $path path: $url"
    if [ "$sha" != "$SHA" ]; then
      echo "FAIL $path path: $REF is at ${sha:0:12} now, not ${SHA:0:12}, so the run tests another commit. That commit's own e2e run checks it."
      return 1
    fi

    conclusion=""
    for ((i = 1; i <= WAIT_TRIES; i++)); do
      status="$(gh run view "$id" --repo "$REPO" --json status,conclusion,url 2>/dev/null)"
      if [ "$(jq -r .status <<<"$status" 2>/dev/null)" = completed ]; then
        conclusion="$(jq -r .conclusion <<<"$status")"
        break
      fi
      sleep "$POLL"
    done
    case "$conclusion" in
      success)
        if [ "$path" = build ] && ! RUN_ID="$id" REPO="$REPO" bash "$(dirname "${BASH_SOURCE[0]}")/e2e-version-tag.sh" check; then
          echo "FAIL $path path: the version tag check failed: $url"
          return 1
        fi
        echo "PASS $path path: $url"
        return 0
        ;;
      cancelled)
        echo "The $path path's run was cancelled (GitHub keeps one run waiting for the e2e app, and another joined); starting it again."
        ;;
      "")
        echo "FAIL $path path: the run didn't finish in time: $url"
        return 1
        ;;
      *)
        echo "FAIL $path path: the run ended $conclusion: $url"
        return 1
        ;;
    esac
  done
  echo "FAIL $path path: cancelled $RETRIES times; run the E2E workflow again when fewer e2e runs are waiting"
  return 1
}

failed=0
# One after the other: two runs waiting at once would cancel each other.
for path in build image; do
  run_path "$path" || failed=1
done
exit "$failed"
