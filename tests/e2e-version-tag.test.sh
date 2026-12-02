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
expect "kx 1.2.0: the image kx must push" contains "$OUT" "e2e-version-tag: expect-pushed e2e-gi42/kx-ci-e2e-action-repository:99999.0.0-e2e.4676.1.build.1.2"
expect "kx 1.2.0: the commit has the version tag" [ "$(git -C "$WS" tag --points-at HEAD)" = v99999.0.0-e2e.4676.1.build.1.2 ]
expect "kx 1.2.0: the tag is annotated" [ "$(git -C "$WS" cat-file -t v99999.0.0-e2e.4676.1.build.1.2)" = tag ]
expect "kx 1.2.0: says what it checks" contains "$OUT" "The Action pins kx 1.2.0"
expect "kx 1.2.0: only the repository is a step output" [ "$OUTPUTS" = repository=kx-ci-e2e-action-repository ]

setup "$(action_dir 1.10.3)"
expect "kx 1.10.3 counts as newer than 1.2.0" contains "$OUT" "e2e-version-tag: expect-pushed e2e-gi42/kx-ci-e2e-action-repository:99999.0.0-e2e.4676.1.build.1.2"
setup "$(action_dir 1.2.0-rc.1)"
expect "a 1.2.0 release candidate has the features" contains "$OUTPUTS" "repository=kx-ci-e2e-action-repository"

for old in 1.0.0 1.1.0 1.1.0-rc.1; do
  setup "$(action_dir "$old")"
  expect "kx $old: setup passes" [ "$RC" -eq 0 ]
  expect "kx $old: no outputs" [ -z "$OUTPUTS" ]
  expect "kx $old: no tag" [ -z "$(git -C "$WS" tag)" ]
  expect "kx $old: a notice says why" contains "$OUT" "::notice title=e2e::The Action pins kx $old, which has no repository input or version tags (kx 1.2.0 added them), so the build path checks neither."
  expect "kx $old: the marker the E2E job reads" contains "$OUT" "e2e-version-tag: no-version-tag-check (the Action pins kx $old)"
done

setup "$(action_dir 1.2.0)" REQUEST=
expect "without a request, the run's ID and attempt" contains "$OUT" "e2e-version-tag: expect-pushed e2e-gi42/kx-ci-e2e-action-repository:99999.0.0-e2e.99.2"
setup "$(action_dir 1.2.0)" GITHUB_RUN_ATTEMPT=3
expect "a re-run of the build run gets a tag of its own" contains "$OUT" "e2e-version-tag: expect-pushed e2e-gi42/kx-ci-e2e-action-repository:99999.0.0-e2e.4676.1.build.1.3"
expect "a workspace without origin still sets up" [ "$RC" -eq 0 ]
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

echo "# a release commit (the post-publish smoke)"
export GIT_CONFIG_NOSYSTEM=1
# highest TAG...: the version kx gives the image, by kx's rule (the highest
# version among the commit's tags, in semantic versioning's order).
highest() {
  python3 - "$@" <<'PY'
import re, sys
def key(v):
    core, _, pre = v.partition("-")
    nums = [int(x) for x in core.split(".")]
    if not pre:
        return (nums, 1, [])
    return (nums, 0, [(0, int(p), "") if p.isdigit() else (1, 0, p) for p in pre.split(".")])
vs = [m.group(1) for t in sys.argv[1:] for m in [re.match(r"^v?([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?)$", t)] if m]
print(max(vs, key=key) if vs else "")
PY
}
# release_origin TAG...: an origin whose newest commit has these annotated
# tags, and a checkout of it made the way actions/checkout makes one.
release_origin() {
  local src="$TMP_ROOT/release-src.$RANDOM" t
  git init -q "$src"
  git -C "$src" -c user.name=t -c user.email=t@t.invalid commit -q --allow-empty -m "release"
  for t in "$@"; do git -C "$src" -c user.name=t -c user.email=t@t.invalid tag -a -m "$t" "$t"; done
  WS="$TMP_ROOT/release-ws.$RANDOM"
  git clone -q --no-tags --depth 1 "file://$src" "$WS"
}
# setup_in_ws: run "setup" in $WS as the deploy job does.
setup_in_ws() {
  : >"$TMP_ROOT/output"
  OUT="$(cd "$WS" && env ACTION_DIR="$(action_dir 1.2.0)" APP=kx-ci-e2e-action ORG=e2e-gi42 REQUEST=4676.1.build.1 \
    GITHUB_OUTPUT="$TMP_ROOT/output" GITHUB_RUN_ID=99 GITHUB_RUN_ATTEMPT=2 bash "$SCRIPT" setup 2>&1)"
  RC=$?
  OUTPUTS="$(cat "$TMP_ROOT/output")"
}

release_origin v1.2.0 v1.3.0-rc.1
setup_in_ws
expect "on a release commit, setup passes" [ "$RC" -eq 0 ]
# Then the Action fetches the commit's version tags from origin, as it does before kx builds.
bash "$REPO_ROOT/scripts/version-tags.sh" "$WS" >/dev/null 2>&1
tags="$(git -C "$WS" tag --points-at HEAD | tr '\n' ' ')"
read -ra tag_list <<<"$tags"
expect "the Action fetched the release's tags too" contains "$tags" "v1.2.0"
expect "kx gives the image the e2e tag, not the release's" [ "$(highest "${tag_list[@]}")" = 99999.0.0-e2e.4676.1.build.1.2 ]

release_origin v99999.1.0
setup_in_ws
expect "a version tag on origin that outranks the e2e tag fails setup" [ "$RC" -eq 1 ]
expect "it says which" contains "$OUT" "v99999.1.0 on this commit outranks the e2e tag"
expect "it tags nothing" [ -z "$(git -C "$WS" tag)" ]
expect "it writes no outputs" [ -z "$OUTPUTS" ]
release_origin v99999999999999999999.0.0
setup_in_ws
expect "a major too large for a shell number still outranks" contains "$OUT" "v99999999999999999999.0.0 on this commit outranks the e2e tag"
# Only the checked-out commit's tags count: a high version on an older commit is fine.
release_origin v99999.0.0
src="$(git -C "$WS" remote get-url origin)"
src="${src#file://}"
git -C "$src" -c user.name=t -c user.email=t@t.invalid commit -q --allow-empty -m "next"
git -C "$src" -c user.name=t -c user.email=t@t.invalid tag -a -m v1.2.0 v1.2.0
WS="$TMP_ROOT/release-ws.$RANDOM"
git clone -q --no-tags --depth 1 "file://$src" "$WS"
setup_in_ws
expect "an older commit's version tag doesn't count" [ "$RC" -eq 0 ]
release_origin v1.2.0
git -C "$WS" -c user.name=t -c user.email=t@t.invalid tag -a -m x v100000.0.0
setup_in_ws
expect "a local version tag that outranks the e2e tag fails setup" contains "$OUT" "v100000.0.0 on this commit outranks the e2e tag"

echo "# check"
FAKEBIN="$TMP_ROOT/fakebin"
mkdir -p "$FAKEBIN"
# The fake gh answers the jobs list with the job "Deploy with the Action"
# (ID 501) and its log with $FAKE_LOG, after $FAKE_LOG_LATE empty answers
# (counted in $TMP_ROOT/log-calls).
cat >"$FAKEBIN/gh" <<'FAKE'
#!/usr/bin/env bash
if [ "$1 $2" = "run view" ]; then
  # The run's log archive: $FAKE_RUNLOG, or none.
  [ -n "${FAKE_RUNLOG-}" ] || { echo "gh: log not found" >&2; exit 1; }
  printf '%s\n' "$FAKE_RUNLOG"
  exit 0
fi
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

MARK="2026-12-02T09:59:00.0000000Z e2e-version-tag: expect-pushed e2e-gi42/kx-ci-e2e-action-repository:99999.0.0-e2e.4676.1.build.1.2"
PUSH="2026-12-02T10:00:00.0000000Z ✓ Pushed    registry.kubernetix.ai/e2e-gi42/kx-ci-e2e-action-repository:99999.0.0-e2e.4676.1.build.1.2  12s"
GOOD="$MARK"$'\n'"$PUSH"
# check_log [VAR=VALUE...]: run "check" against the fake gh.
check_log() {
  rm -f "$TMP_ROOT/log-calls"
  OUT="$(env PATH="$FAKEBIN:$PATH" CALLS="$TMP_ROOT/log-calls" E2E_POLL_SECONDS=0 E2E_LOG_TRIES=3 \
    GH_TOKEN=x REPO=acme/deploy RUN_ID=77 FAKE_LOG="$GOOD" "$@" bash "$SCRIPT" check 2>&1)"
  RC=$?
  OUTPUTS=""
}

check_log
expect "the Pushed line with the version tag passes" [ "$RC" -eq 0 ]
expect "it says so" contains "$OUT" "PASS version-tag: kx pushed registry.kubernetix.ai/e2e-gi42/kx-ci-e2e-action-repository:99999.0.0-e2e.4676.1.build.1.2"
check_log FAKE_LOG_LATE=2
expect "a log that isn't there yet is fetched again" [ "$RC" -eq 0 ]
check_log FAKE_LOG_LATE=5
expect "a log that never comes fails" contains "$OUT" "FAIL version-tag: couldn't read the log of the job \"Deploy with the Action\""
expect "that failure exits 1" [ "$RC" -eq 1 ]
expect "it shows gh's last error" contains "$OUT" "last error: gh: Not Found (HTTP 404); gh: log not found"
check_log FAKE_LOG_LATE=5 FAKE_RUNLOG="Deploy with the Action"$'\t'"Run deploy.sh"$'\t'"$MARK"$'\n'"Deploy with the Action"$'\t'"Run deploy.sh"$'\t'"$PUSH"
expect "the run's log archive is used when the job log isn't served" [ "$RC" -eq 0 ]
expect "and checked the same way" contains "$OUT" "PASS version-tag: kx pushed registry.kubernetix.ai/e2e-gi42/kx-ci-e2e-action-repository:99999.0.0-e2e.4676.1.build.1.2"
check_log FAKE_LOG="$MARK"$'\n'"✓ Pushed    registry.kubernetix.ai/e2e-gi42/kx-ci-e2e-action-repository  12s"
expect "a Pushed line without the version tag fails" contains "$OUT" "FAIL version-tag: kx didn't push e2e-gi42/kx-ci-e2e-action-repository:99999.0.0-e2e.4676.1.build.1.2; it pushed registry.kubernetix.ai/e2e-gi42/kx-ci-e2e-action-repository"
expect "that failure exits 1" [ "$RC" -eq 1 ]
# shellcheck disable=SC2016 # $1 is the inner shell's argument
expect "only the word after Pushed is shown" bash -c '! case "$1" in *12s*) true ;; *) false ;; esac' _ "$OUT"
check_log FAKE_LOG="$MARK"$'\n'"✓ Pushed    registry.kubernetix.ai/e2e-gi42/kx-ci-e2e-action:99999.0.0-e2e.4676.1.build.1.2"
expect "the version tag in the app's repository fails" [ "$RC" -eq 1 ]
check_log FAKE_LOG="$MARK"$'\n'"✓ Pushed    registry.kubernetix.ai/e2e-gi42/kx-ci-e2e-action-repository:99999.0.0-e2e.4676.1.build.1.20"
expect "another version tag that starts the same fails" [ "$RC" -eq 1 ]
check_log FAKE_LOG="$MARK"$'\n'"echo registry.kubernetix.ai/e2e-gi42/kx-ci-e2e-action-repository:99999.0.0-e2e.4676.1.build.1.2"
expect "the tag outside a Pushed line fails" contains "$OUT" "it pushed nothing"
check_log FAKE_LOG="2026-12-02T09:59:00.0000000Z e2e-version-tag: no-version-tag-check (the Action pins kx 1.0.0)"$'\n'"$PUSH"
expect "a run whose Action has no version tags is skipped" [ "$RC" -eq 0 ]
expect "the skip says why" contains "$OUT" "SKIP version-tag: the Action pins kx 1.0.0"
check_log FAKE_LOG="$PUSH"
expect "a log with neither marker fails" contains "$OUT" "FAIL version-tag: the log of the job \"Deploy with the Action\" in run 77 doesn't say which image kx must push"
expect "that failure exits 1" [ "$RC" -eq 1 ]
check_log FAKE_LOG="e2e-version-tag: expect-pushed e2e-gi42/x:1.0.0;rm"$'\n'"$PUSH"
expect "a marker that isn't an image name fails" contains "$OUT" "FAIL version-tag: the log of the job \"Deploy with the Action\" in run 77 doesn't say which image kx must push"
check_log FAKE_JOB_ID=600
expect "a deploy job whose log can't be read fails" contains "$OUT" "FAIL version-tag: couldn't read the log"
check_log FAKE_JOB_NAME="Something else"
expect "a run without the deploy job fails" contains "$OUT" "FAIL version-tag: couldn't read the log of the job \"Deploy with the Action\""
check_log RUN_ID=
expect "an empty RUN_ID is refused" [ "$RC" -eq 2 ]

echo "# usage"
OUT="$(bash "$SCRIPT" other 2>&1)"
RC=$?
expect "an unknown mode is refused" [ "$RC" -eq 2 ]

finish
