#!/usr/bin/env bash
# Tests for scripts/e2e-check.sh, with a fake curl for the deployed app.
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

FAKEBIN="$TMP_ROOT/fakebin"
mkdir -p "$FAKEBIN"
# The fake curl answers https://app.example.test with $FAKE_CODE and the
# page $FAKE_PAGE.
cat >"$FAKEBIN/curl" <<'FAKE'
#!/usr/bin/env bash
out=/dev/stdout fmt="" url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift ;;
    -w) fmt="$2"; shift ;;
    --max-time) shift ;;
    -*) ;;
    *) url="$1" ;;
  esac
  shift
done
[ "$url" = https://app.example.test ] || { echo "curl: (6) Could not resolve host" >&2; exit 6; }
printf '%s\n' "${FAKE_PAGE:-}" >"$out"
printf '%s' "${fmt//%\{http_code\}/${FAKE_CODE:-200}}"
FAKE
chmod 0755 "$FAKEBIN/curl"

DIGEST="sha256:$(printf 'a%.0s' {1..64})"
BUILT="registry.kubernetix.ai/e2e-gi42/kx-ci-e2e@$DIGEST"

# check [VAR=VALUE...]: run the script with good build-path outputs, changed by the arguments.
check() {
  OUT="$(env PATH="$FAKEBIN:$PATH" E2E_POLL_TRIES=2 E2E_POLL_SECONDS=0 \
    E2E_PATH=build APP=kx-ci-e2e ORG=e2e-gi42 URL=https://app.example.test DEPLOYMENT_ID=dep-1 VERSION=v12 \
    IMAGE="$BUILT" WANT_IMAGE="" WANT_TEXT="kx deploy e2e 77" FAKE_PAGE="<p>kx deploy e2e 77</p>" \
    "$@" bash "$REPO_ROOT/scripts/e2e-check.sh" 2>&1)"
  RC=$?
}
expect() { # NAME CONDITION...
  local name="$1"
  shift
  if "$@"; then pass "$name"; else fail_test "$name" "rc=$RC" "output: $OUT"; fi
}

check
expect "good build-path outputs pass" [ "$RC" -eq 0 ]
expect "each output is checked" contains "$OUT" "PASS outputs: url https://app.example.test, deployment-id dep-1, version v12, image $BUILT"
expect "the page is checked" contains "$OUT" "PASS page: https://app.example.test answers 200 with \"kx deploy e2e 77\""

check E2E_PATH=image IMAGE=nginx/nginx-unprivileged:1.30-alpine WANT_IMAGE=nginx/nginx-unprivileged:1.30-alpine WANT_TEXT="Welcome to nginx" FAKE_PAGE="<h1>Welcome to nginx!</h1>"
expect "good image-path outputs pass" [ "$RC" -eq 0 ]
check E2E_PATH=image IMAGE="$BUILT" WANT_IMAGE=nginx/nginx-unprivileged:1.30-alpine WANT_TEXT="Welcome to nginx" FAKE_PAGE="<h1>Welcome to nginx!</h1>"
expect "the image path must output the image it was given" contains "$OUT" "FAIL outputs: image is $BUILT; want nginx/nginx-unprivileged:1.30-alpine"

check URL=""
expect "an empty url fails" contains "$OUT" "FAIL outputs: url is \"\""
check DEPLOYMENT_ID=""
expect "an empty deployment-id fails" contains "$OUT" "FAIL outputs: deployment-id is empty"
check VERSION=12
expect "a version without v fails" contains "$OUT" "FAIL outputs: version is \"12\""
check IMAGE=registry.kubernetix.ai/e2e-gi42/kx-ci-e2e:3f9c2a1b7d4e
expect "a build-path image not by digest fails" contains "$OUT" "FAIL outputs: image is registry.kubernetix.ai/e2e-gi42/kx-ci-e2e:3f9c2a1b7d4e; want e2e-gi42/kx-ci-e2e@sha256:"
check IMAGE="registry.kubernetix.ai/other/kx-ci-e2e@$DIGEST"
expect "a build-path image of another org fails" contains "$OUT" "FAIL outputs: image is registry.kubernetix.ai/other/kx-ci-e2e@"
# With the repository input, the build path's image is in that repository.
REPO_IMAGE="registry.kubernetix.ai/e2e-gi42/kx-ci-e2e-repository@$DIGEST"
check REPOSITORY=kx-ci-e2e-repository IMAGE="$REPO_IMAGE"
expect "an image in the repository input's repository passes" [ "$RC" -eq 0 ]
check REPOSITORY=kx-ci-e2e-repository
expect "with the repository input, an image in the app's repository fails" contains "$OUT" "FAIL outputs: image is $BUILT; want e2e-gi42/kx-ci-e2e-repository@sha256:<digest>"
check REPOSITORY=kx-ci-e2e-repository IMAGE="registry.kubernetix.ai/e2e-gi42/kx-ci-e2e-repository-x@$DIGEST"
expect "a repository that only starts like the input fails" contains "$OUT" "FAIL outputs: image is registry.kubernetix.ai/e2e-gi42/kx-ci-e2e-repository-x@"
check FAKE_CODE=502
expect "a page that doesn't answer 200 fails" contains "$OUT" "FAIL page: https://app.example.test answered 502"
check FAKE_PAGE="an older page"
expect "a page without this run's text fails" contains "$OUT" "FAIL page: https://app.example.test answered 200 without \"kx deploy e2e 77\""
expect "a failure exits 1" [ "$RC" -eq 1 ]
check E2E_PATH=other
expect "an unknown path is refused" [ "$RC" -eq 2 ]

finish
