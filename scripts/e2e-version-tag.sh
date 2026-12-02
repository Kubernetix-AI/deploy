#!/usr/bin/env bash
# e2e-version-tag.sh: the e2e build path's repository input and version tag.
#
#   setup  Run in the checkout, before the Action. When the Action's kx has
#          the repository input and version tags (kx 1.2.0 or later), tags
#          the checked-out commit v99999.0.0-e2e.<request>.<attempt> (an
#          annotated tag in this checkout only: it is never pushed) and
#          writes the step output repository (<app>-repository, for the
#          Action's repository input), and the marker line "e2e-version-tag:
#          expect-pushed <org>/<repository>:<version>", the image kx must
#          push. Otherwise writes no outputs, says why in a notice, and the
#          marker "e2e-version-tag: no-version-tag-check (...)". kx gives
#          the image the highest version among the commit's tags, and the
#          Action fetches them from origin, so on a
#          release commit (the post-publish smoke) the e2e tag must outrank
#          the release's: setup fails when the commit has a version tag of
#          99999 or higher, here or on origin. The run attempt makes a
#          re-run's tag a new one (kx never moves a version tag).
#   check  Run by the E2E job (scripts/e2e-dispatch.sh) once the build run
#          has completed (GitHub serves a job's log only then): reads that
#          run's deploy job log and passes when kx's Pushed line names the
#          image setup's marker line says kx must push, so the Action gave
#          kx the commit's version tag and the repository input, and kx put
#          the tag on the image it deployed (kx deploys nothing when it
#          can't). Skips when the marker says the Action's kx has neither;
#          fails when the log can't be read or has neither marker.
#
# Environment for setup:
#   ACTION_DIR   the folder of the Action under test (its action.yml pins kx)
#   APP, ORG     the e2e app and its organization
#   REQUEST      the run's request ID from the E2E job (default: the run's ID)
#   GITHUB_RUN_ATTEMPT, GITHUB_RUN_ID  set by GitHub Actions
# Environment for check:
#   GH_TOKEN     a token that can read the run's jobs and logs (actions: read)
#   REPO         owner/name of this repository
#   RUN_ID       the completed build run's ID
#   JOB          the deploy job's name (default "Deploy with the Action")
# Exits 1 when a check fails, 2 on bad input.
set -uo pipefail

# The first kx with the repository input and version tags.
NEEDS_KX=1.2.0
# setup's marker lines in the deploy job's log, which check reads.
MARK_PUSHED="e2e-version-tag: expect-pushed"
MARK_NONE="e2e-version-tag: no-version-tag-check"
# The e2e tag's major version: above any release's.
E2E_MAJOR=99999
# A git tag that names a version, as kx reads them.
version_re='^v?(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z.-]+)?$'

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
    echo "$MARK_NONE (the Action pins kx $pinned)"
    return 0
  fi
  request="${REQUEST:-${GITHUB_RUN_ID:-}}.${GITHUB_RUN_ATTEMPT:-1}"
  if ! [[ "$request" =~ ^$semver_id(\.$semver_id)*$ ]]; then
    echo "e2e-version-tag: the request \"$request\" can't be part of a version tag" >&2
    return 2
  fi
  tag="v$E2E_MAJOR.0.0-e2e.$request"
  outranking "$tag" || return 1
  repository="${APP:?}-repository"
  pushed="${ORG:?}/$repository:${tag#v}"
  if ! git -c user.name="Action e2e" -c user.email=action-e2e@example.invalid tag -a "$tag" -m "Action e2e $request"; then
    echo "e2e-version-tag: couldn't tag the checked-out commit $tag" >&2
    return 1
  fi
  echo "repository=$repository" >>"${GITHUB_OUTPUT:?}"
  echo "The Action pins kx $pinned: the build path deploys with the repository input $repository, and the commit is tagged $tag (in this checkout only), so kx must push $pushed."
  echo "$MARK_PUSHED $pushed"
}

# outranking TAG: fail when the checked-out commit has a version tag, here
# or on origin, that kx could pick over TAG (major version E2E_MAJOR or
# higher). Without an answer from origin, the Action can't fetch its tags
# either.
outranking() {
  local head listing remote sha ref name
  head="$(git rev-parse HEAD)" || return 1
  listing="$(git tag --list --points-at HEAD | sed 's|^|local refs/tags/|')"
  if remote="$(GIT_TERMINAL_PROMPT=0 git ls-remote --tags origin 2>/dev/null)"; then
    listing+=$'\n'"$remote"
  else
    echo "e2e-version-tag: origin didn't list its tags; only this checkout's are checked"
  fi
  while read -r sha ref; do
    [ "$sha" = local ] || [ "$sha" = "$head" ] || continue
    name="${ref#refs/tags/}"
    name="${name%^\{\}}"
    if [[ "$name" =~ $version_re ]] && [ "${#BASH_REMATCH[1]}" -ge "${#E2E_MAJOR}" ] &&
      { [ "${#BASH_REMATCH[1]}" -gt "${#E2E_MAJOR}" ] || [ "${BASH_REMATCH[1]}" -ge "$E2E_MAJOR" ]; }; then
      echo "e2e-version-tag: $name on this commit outranks the e2e tag $1, so kx would push the image under it; delete $name (it isn't a release kx publishes) and run the e2e again" >&2
      return 1
    fi
  done <<<"$listing"
  return 0
}

check() {
  local job="${JOB:-Deploy with the Action}" tries="${E2E_LOG_TRIES:-30}" poll="${E2E_POLL_SECONDS:-10}"
  local id="" log="" err="" errfile i line j pushed="" got="" words=()
  if [ -z "${REPO:-}" ] || [ -z "${RUN_ID:-}" ]; then
    echo "e2e-version-tag: REPO and RUN_ID are needed" >&2
    return 2
  fi
  errfile="$(mktemp)"
  # A completed run's job logs can take a while to be served: try the job's
  # log, then the run's log archive, for up to tries x poll seconds.
  for ((i = 1; i <= tries; i++)); do
    if [ -z "$id" ]; then
      id="$(gh api "repos/$REPO/actions/runs/$RUN_ID/jobs?per_page=100" \
        --jq ".jobs[] | select(.name == \"$job\") | .id" 2>"$errfile" | head -n 1)"
      [ -n "$id" ] || err="$(tail -n 1 "$errfile")"
    fi
    if [ -n "$id" ]; then
      if log="$(gh api "repos/$REPO/actions/jobs/$id/logs" 2>"$errfile")" && [ -n "$log" ]; then
        break
      fi
      err="$(tail -n 1 "$errfile")"
      if log="$(gh run view "$RUN_ID" --repo "$REPO" --log --job "$id" 2>"$errfile")" && [ -n "$log" ]; then
        break
      fi
      err="${err:+$err; }$(tail -n 1 "$errfile")"
    fi
    log=""
    [ "$i" -lt "$tries" ] && sleep "$poll"
  done
  rm -f "$errfile"
  if [ -z "$log" ]; then
    echo "FAIL version-tag: couldn't read the log of the job \"$job\" in run $RUN_ID (last error: ${err:-none})"
    return 1
  fi
  # setup's marker: the image kx must push, or why there is nothing to check.
  while IFS= read -r line; do
    case "$line" in
      *"$MARK_PUSHED "*)
        pushed="${line##*"$MARK_PUSHED "}"
        pushed="${pushed%%[[:space:]]*}"
        [[ "$pushed" =~ ^[a-z0-9][a-z0-9._/-]*:[0-9A-Za-z._-]+$ ]] || pushed=""
        break
        ;;
      *"$MARK_NONE "*)
        line="${line##*"$MARK_NONE ("}"
        echo "SKIP version-tag: ${line%%)*}, which has no repository input or version tags"
        return 0
        ;;
    esac
  done <<<"$log"
  if [ -z "$pushed" ]; then
    echo "FAIL version-tag: the log of the job \"$job\" in run $RUN_ID doesn't say which image kx must push"
    return 1
  fi
  # kx's step line: "✓ Pushed    registry.kubernetix.ai/<org>/<repository>:<tag>  12s".
  # The word after "Pushed" must end with /<pushed>; only that word is shown.
  while IFS= read -r line; do
    read -ra words <<<"$line"
    for ((j = 0; j + 1 < ${#words[@]}; j++)); do
      [ "${words[j]}" = Pushed ] || continue
      [ -n "$got" ] || got="${words[j + 1]}"
      case "${words[j + 1]}" in
        */"$pushed")
          echo "PASS version-tag: kx pushed ${words[j + 1]}, the commit's version tag in the repository input's repository"
          return 0
          ;;
      esac
      break
    done
  done <<<"$log"
  echo "FAIL version-tag: kx didn't push $pushed; it pushed ${got:-nothing}"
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
