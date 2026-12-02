#!/usr/bin/env bash
# e2e-check.sh: check what the Action output after an e2e deploy, and that
# the app's URL serves what was deployed.
#
# Environment:
#   E2E_PATH       build (the Action built a Dockerfile) or image (it
#                  deployed WANT_IMAGE)
#   APP, ORG       the e2e app and its organization
#   URL, DEPLOYMENT_ID, VERSION, IMAGE
#                  the Action's outputs
#   WANT_IMAGE     the image the image path deployed
#   REPOSITORY     optional: the repository input the build path was given
#                  (by default the image goes to the app's repository)
#   WANT_TEXT      text the page at URL must have
# Prints PASS or FAIL for the outputs and for the page; exits 1 if either failed.
set -uo pipefail

TRIES="${E2E_POLL_TRIES:-18}"
SLEEP="${E2E_POLL_SECONDS:-5}"
failed=0
bad=()

case "${E2E_PATH:-}" in
  build | image) ;;
  *) echo "e2e-check: E2E_PATH must be build or image" >&2; exit 2 ;;
esac

[[ "${URL:-}" == https://?* ]] || bad+=("url is \"${URL:-}\"; want an https:// URL")
[ -n "${DEPLOYMENT_ID:-}" ] || bad+=("deployment-id is empty")
[[ "${VERSION:-}" =~ ^v[1-9][0-9]*$ ]] || bad+=("version is \"${VERSION:-}\"; want v and a number, like v15")
if [ "$E2E_PATH" = build ]; then
  repo="${REPOSITORY:-${APP:-}}"
  [[ "${IMAGE:-}" =~ /${ORG:-}/${repo}@sha256:[0-9a-f]{64}$ ]] ||
    bad+=("image is ${IMAGE:-empty}; want ${ORG:-}/${repo}@sha256:<digest>, the image the Action built, by digest")
elif [ "${IMAGE:-}" != "${WANT_IMAGE:-}" ]; then
  bad+=("image is ${IMAGE:-empty}; want ${WANT_IMAGE:-}, the image the Action was given")
fi
if [ ${#bad[@]} -eq 0 ]; then
  echo "PASS outputs: url $URL, deployment-id $DEPLOYMENT_ID, version $VERSION, image $IMAGE"
else
  failed=1
  for b in "${bad[@]}"; do echo "FAIL outputs: $b"; done
fi

code=000
body=""
if [[ "${URL:-}" == https://?* ]]; then
  page="$(mktemp)"
  trap 'rm -f "$page"' EXIT
  for ((i = 1; i <= TRIES; i++)); do
    code="$(curl -sS --max-time 20 -o "$page" -w '%{http_code}' "$URL" 2>/dev/null)" || code=000
    body="$(cat "$page")"
    [ "$code" = 200 ] && [[ "$body" == *"$WANT_TEXT"* ]] && break
    [ "$i" -lt "$TRIES" ] && sleep "$SLEEP"
  done
fi
if [ "$code" = 200 ] && [[ "$body" == *"$WANT_TEXT"* ]]; then
  echo "PASS page: $URL answers 200 with \"$WANT_TEXT\""
elif [ "$code" = 200 ]; then
  failed=1
  echo "FAIL page: $URL answered 200 without \"$WANT_TEXT\""
else
  failed=1
  echo "FAIL page: ${URL:-the URL} answered $code; want 200 with \"$WANT_TEXT\""
fi
exit "$failed"
