#!/usr/bin/env bash
# Tests for scripts/e2e-version-tag.sh: "setup" against local git
# repositories and Action folders, "check" with a fake gh.
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT="$REPO_ROOT/scripts/e2e-version-tag.sh"

# action_dir VERSION: an Action folder whose action.yml pins kx VERSION.
action_dir() {
  local dir="$TMP_ROOT/action-$1"
  mkdir -p "$dir"
  printf 'inputs:\n  kx-version:\n    required: false\n    default: "%s" # pinned kx version: written by scripts/publish-action.sh\n' "$1" >"$dir/action.yml"
  printf '%s' "$dir"
}

# workspace: a new git repository with one commit, like the e2e checkout.
workspace() {
  WS="$(mktemp -d "$TMP_ROOT/ws.XXXXXX")"
  git -C "$WS" init -q
  git -C "$WS" -c user.name=t -c user.email=t@t.invalid commit -q --allow-empty -m one
}

# setup ACTION_DIR [VAR=VALUE...]: run "setup" in a new workspace.
setup() {
  local dir="$1"
  shift
  workspace
  : >"$TMP_ROOT/output"
  OUT="$(cd "$WS" && env ACTION_DIR="$dir" APP=kx-ci-e2e-action ORG=e2e-gi42 REQUEST=4676.1.build.1 \
    GITHUB_OUTPUT="$TMP_ROOT/output" GITHUB_RUN_ID=99 GITHUB_RUN_ATTEMPT=2 "$@" bash "$SCRIPT" setup 2>&1)"
  RC=$?
  OUTPUTS="$(cat "$TMP_ROOT/output")"
}
expect() { # NAME CONDITION...
  local name="$1"
  shift
  if "$@"; then pass "$name"; else fail_test "$name" "rc=$RC" "output: $OUT" "outputs: ${OUTPUTS-}"; fi
}

echo "# setup"
setup "$(action_dir 1.2.0)"
expect "kx 1.2.0: setup passes" [ "$RC" -eq 0 ]
expect "kx 1.2.0: the repository input" contains "$OUTPUTS" "repository=kx-ci-e2e-action-repository"
expect "kx 1.2.0: the image kx must push" contains "$OUTPUTS" "pushed=e2e-gi42/kx-ci-e2e-action-repository:0.0.0-e2e.4676.1.build.1"
expect "kx 1.2.0: the commit has the version tag" [ "$(git -C "$WS" tag --points-at HEAD)" = v0.0.0-e2e.4676.1.build.1 ]
expect "kx 1.2.0: the tag is annotated" [ "$(git -C "$WS" cat-file -t v0.0.0-e2e.4676.1.build.1)" = tag ]
expect "kx 1.2.0: says what it checks" contains "$OUT" "The Action pins kx 1.2.0"

setup "$(action_dir 1.10.3)"
expect "kx 1.10.3 counts as newer than 1.2.0" contains "$OUTPUTS" "pushed=e2e-gi42/kx-ci-e2e-action-repository:0.0.0-e2e.4676.1.build.1"
setup "$(action_dir 1.2.0-rc.1)"
expect "a 1.2.0 release candidate has the features" contains "$OUTPUTS" "repository=kx-ci-e2e-action-repository"

for old in 1.0.0 1.1.0 1.1.0-rc.1; do
  setup "$(action_dir "$old")"
  expect "kx $old: setup passes" [ "$RC" -eq 0 ]
  expect "kx $old: no outputs" [ -z "$OUTPUTS" ]
  expect "kx $old: no tag" [ -z "$(git -C "$WS" tag)" ]
  expect "kx $old: a notice says why" contains "$OUT" "::notice title=e2e::The Action pins kx $old, which has no repository input or version tags (kx 1.2.0 added them), so the build path checks neither."
done

setup "$(action_dir 1.2.0)" REQUEST=
expect "without a request, the run's ID and attempt" contains "$OUTPUTS" "pushed=e2e-gi42/kx-ci-e2e-action-repository:0.0.0-e2e.99.2"
for bad in "1.01.build" "a b" "x;y" "1..2" "x_y"; do
  setup "$(action_dir 1.2.0)" REQUEST="$bad"
  expect "request \"$bad\" is refused" [ "$RC" -eq 2 ]
done
noyml="$TMP_ROOT/action-none"
mkdir -p "$noyml"
printf 'name: x\n' >"$noyml/action.yml"
setup "$noyml"
expect "an action.yml without a pinned kx is an error" [ "$RC" -eq 2 ]
expect "it says so" contains "$OUT" "can't find the pinned kx version"

echo "# check"
FAKEBIN="$TMP_ROOT/fakebin"
mkdir -p "$FAKEBIN"
# The fake gh answers the jobs list with the job "Deploy with the Action"
# (ID 501) and its log with $FAKE_LOG, after $FAKE_LOG_LATE empty answers
# (counted in $TMP_ROOT/log-calls).
cat >"$FAKEBIN/gh" <<'FAKE'
#!/usr/bin/env bash
[ "$1" = api ] || { echo "fake gh: unexpected $*" >&2; exit 1; }
filter=""
[ "${3-}" = --jq ] && filter="$4"
answer() { if [ -n "$filter" ]; then jq -r "$filter"; else cat; fi; }
case "$2" in
  repos/acme/deploy/actions/runs/77/jobs*)
    printf '{"jobs":[{"id":500,"name":"E2E (build and image paths)"},{"id":%s,"name":"%s"}]}\n' "${FAKE_JOB_ID:-501}" "${FAKE_JOB_NAME:-Deploy with the Action}" | answer
    ;;
  repos/acme/deploy/actions/jobs/501/logs)
    n=$(($(cat "$CALLS" 2>/dev/null || echo 0) + 1))
    echo "$n" >"$CALLS"
    if [ "$n" -le "${FAKE_LOG_LATE:-0}" ]; then echo "gh: Not Found (HTTP 404)" >&2; exit 1; fi
    printf '%s\n' "$FAKE_LOG"
    ;;
  *) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
esac
FAKE
chmod 0755 "$FAKEBIN/gh"

GOOD="2026-12-02T10:00:00.0000000Z ✓ Pushed    registry.kubernetix.ai/e2e-gi42/kx-ci-e2e-action-repository:0.0.0-e2e.4676.1.build.1  12s"
# check_log [VAR=VALUE...]: run "check" against the fake gh.
check_log() {
  rm -f "$TMP_ROOT/log-calls"
  OUT="$(env PATH="$FAKEBIN:$PATH" CALLS="$TMP_ROOT/log-calls" E2E_POLL_SECONDS=0 E2E_LOG_TRIES=3 \
    GH_TOKEN=x REPO=acme/deploy RUN_ID=77 PUSHED=e2e-gi42/kx-ci-e2e-action-repository:0.0.0-e2e.4676.1.build.1 \
    FAKE_LOG="$GOOD" "$@" bash "$SCRIPT" check 2>&1)"
  RC=$?
  OUTPUTS=""
}

check_log
expect "the Pushed line with the version tag passes" [ "$RC" -eq 0 ]
expect "it says so" contains "$OUT" "PASS version-tag: kx pushed registry.kubernetix.ai/e2e-gi42/kx-ci-e2e-action-repository:0.0.0-e2e.4676.1.build.1"
check_log FAKE_LOG_LATE=2
expect "a log that isn't there yet is fetched again" [ "$RC" -eq 0 ]
check_log FAKE_LOG_LATE=5
expect "a log that never comes fails" contains "$OUT" "FAIL version-tag: couldn't read the log of the job \"Deploy with the Action\""
check_log FAKE_LOG="✓ Pushed    registry.kubernetix.ai/e2e-gi42/kx-ci-e2e-action-repository"
expect "a Pushed line without the version tag fails" contains "$OUT" "FAIL version-tag: kx didn't push the image as e2e-gi42/kx-ci-e2e-action-repository:0.0.0-e2e.4676.1.build.1; its Pushed line: Pushed registry.kubernetix.ai/e2e-gi42/kx-ci-e2e-action-repository"
expect "that failure exits 1" [ "$RC" -eq 1 ]
check_log FAKE_LOG="✓ Pushed    registry.kubernetix.ai/e2e-gi42/kx-ci-e2e-action:0.0.0-e2e.4676.1.build.1"
expect "the version tag in the app's repository fails" [ "$RC" -eq 1 ]
check_log FAKE_LOG="✓ Pushed    registry.kubernetix.ai/e2e-gi42/kx-ci-e2e-action-repository:0.0.0-e2e.4676.1.build.10"
expect "another version tag that starts the same fails" [ "$RC" -eq 1 ]
check_log FAKE_LOG="echo registry.kubernetix.ai/e2e-gi42/kx-ci-e2e-action-repository:0.0.0-e2e.4676.1.build.1"
expect "the tag outside a Pushed line fails" contains "$OUT" "its Pushed line: none"
check_log FAKE_JOB_ID=600
expect "a deploy job whose log can't be read fails" contains "$OUT" "FAIL version-tag: couldn't read the log"
check_log FAKE_JOB_NAME="Something else"
expect "a run without the deploy job fails" contains "$OUT" "FAIL version-tag: couldn't read the log of the job \"Deploy with the Action\""
check_log PUSHED=
expect "an empty PUSHED is refused" [ "$RC" -eq 2 ]

echo "# usage"
OUT="$(bash "$SCRIPT" other 2>&1)"
RC=$?
expect "an unknown mode is refused" [ "$RC" -eq 2 ]

finish
