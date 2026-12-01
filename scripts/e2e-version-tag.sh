#!/usr/bin/env bash
# e2e-version-tag.sh: the e2e build path's repository input and version tag.
#
#   setup  Run in the checkout, before the Action. When the Action's kx has
#          the repository input and version tags (kx 1.2.0 or later), tags
#          the checked-out commit v0.0.0-e2e.<request> (an annotated tag in
#          this checkout only: it is never pushed) and writes the step
#          outputs repository (<app>-repository, for the Action's repository
#          input) and pushed (<org>/<repository>:<version>, the image kx must
#          push). Otherwise writes no outputs and says why in a notice.
#   check  In a later job of the same run: reads the deploy job's log and
#          passes when kx's Pushed line names PUSHED, so the Action gave kx
#          the commit's version tag and the repository input, and kx put
#          the tag on the image it deployed (kx deploys nothing when it
#          can't).
#
# Environment for setup:
#   ACTION_DIR   the folder of the Action under test (its action.yml pins kx)
#   APP, ORG     the e2e app and its organization
#   REQUEST      the run's request ID from the E2E job (default: the run's
#                ID and attempt)
# Environment for check:
#   GH_TOKEN     a token that can read this run's jobs and logs (actions: read)
#   REPO         owner/name of this repository
#   RUN_ID       this run's ID
#   PUSHED       the setup's pushed output
#   JOB          the deploy job's name (default "Deploy with the Action")
# Exits 1 when a check fails, 2 on bad input.
set -uo pipefail

# The first kx with the repository input and version tags.
NEEDS_KX=1.2.0

# semver_id: one identifier of a semantic version's pre-release.
semver_id='(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)'

setup() {
  local yml="${ACTION_DIR:?}/action.yml" pinned request tag repository pushed
  pinned="$(sed -n 's/^ *default: "\([^"]*\)" *# pinned kx version.*/\1/p' "$yml" 2>/dev/null | head -n 1)"
  if [ -z "$pinned" ]; then
    echo "e2e-version-tag: can't find the pinned kx version in $yml" >&2
    return 2
  fi
  # sort -V puts 1.2.0 before 1.2.0-rc.1 and 1.10.0: a pre-release of 1.2.0
  # has what 1.2.0 has.
  if [ "$(printf '%s\n' "$NEEDS_KX" "$pinned" | sort -V | head -n 1)" != "$NEEDS_KX" ]; then
    echo "::notice title=e2e::The Action pins kx $pinned, which has no repository input or version tags (kx $NEEDS_KX added them), so the build path checks neither."
    return 0
  fi
  request="${REQUEST:-${GITHUB_RUN_ID:-}.${GITHUB_RUN_ATTEMPT:-}}"
  if ! [[ "$request" =~ ^$semver_id(\.$semver_id)*$ ]]; then
    echo "e2e-version-tag: the request \"$request\" can't be part of a version tag" >&2
    return 2
  fi
  tag="v0.0.0-e2e.$request"
  repository="${APP:?}-repository"
  pushed="${ORG:?}/$repository:${tag#v}"
  if ! git -c user.name="Action e2e" -c user.email=action-e2e@example.invalid tag -a "$tag" -m "Action e2e $request"; then
    echo "e2e-version-tag: couldn't tag the checked-out commit $tag" >&2
    return 1
  fi
  {
    echo "repository=$repository"
    echo "pushed=$pushed"
  } >>"${GITHUB_OUTPUT:?}"
  echo "The Action pins kx $pinned: the build path deploys with the repository input $repository, and the commit is tagged $tag (in this checkout only), so kx must push $pushed."
}

check() {
  local job="${JOB:-Deploy with the Action}" tries="${E2E_LOG_TRIES:-12}" poll="${E2E_POLL_SECONDS:-10}"
  local id="" log="" i line j pushed_line="" words=()
  if [ -z "${PUSHED:-}" ] || [ -z "${REPO:-}" ] || [ -z "${RUN_ID:-}" ]; then
    echo "e2e-version-tag: PUSHED, REPO and RUN_ID are needed" >&2
    return 2
  fi
  for ((i = 1; i <= tries; i++)); do
    if [ -z "$id" ]; then
      id="$(gh api "repos/$REPO/actions/runs/$RUN_ID/jobs?per_page=100" \
        --jq ".jobs[] | select(.name == \"$job\") | .id" 2>/dev/null | head -n 1)"
    fi
    # A job's log can take a moment to appear after it ends.
    if [ -n "$id" ] && log="$(gh api "repos/$REPO/actions/jobs/$id/logs" 2>/dev/null)" && [ -n "$log" ]; then
      break
    fi
    log=""
    [ "$i" -lt "$tries" ] && sleep "$poll"
  done
  if [ -z "$log" ]; then
    echo "FAIL version-tag: couldn't read the log of the job \"$job\" in run $RUN_ID"
    return 1
  fi
  # kx's step line: "✓ Pushed    registry.kubernetix.ai/<org>/<repository>:<tag>  12s".
  # The word after "Pushed" must end with /PUSHED.
  while IFS= read -r line; do
    read -ra words <<<"$line"
    for ((j = 0; j + 1 < ${#words[@]}; j++)); do
      [ "${words[j]}" = Pushed ] || continue
      [ -n "$pushed_line" ] || pushed_line="${words[*]:j}"
      case "${words[j + 1]}" in
        */"$PUSHED")
          echo "PASS version-tag: kx pushed ${words[j + 1]}, the commit's version tag in the repository input's repository"
          return 0
          ;;
      esac
      break
    done
  done <<<"$log"
  echo "FAIL version-tag: kx didn't push the image as $PUSHED; its Pushed line: ${pushed_line:-none}"
  return 1
}

case "${1:-}" in
  setup) setup ;;
  check) check ;;
  *)
    echo "usage: e2e-version-tag.sh setup|check" >&2
    exit 2
    ;;
esac
