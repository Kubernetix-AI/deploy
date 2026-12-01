#!/usr/bin/env bash
# Tests for scripts/e2e-dispatch.sh, with a fake gh that starts and finishes
# runs as told. No network.
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

FAKEBIN="$TMP_ROOT/fakebin"
mkdir -p "$FAKEBIN"
# The fake gh: "workflow run" starts a run whose conclusion is the next word
# of $FAKE_OUTCOMES (success, failure, cancelled, or lost: never shows up);
# "run list" and "run view" report runs. Every call goes to $FAKE_STATE/calls.
cat >"$FAKEBIN/gh" <<'EOF'
#!/usr/bin/env bash
S="$FAKE_STATE"
printf '%s\n' "$*" >>"$S/calls"
case "$1 $2" in
  "workflow run")
    n=$(($(cat "$S/count" 2>/dev/null || echo 0) + 1))
    echo "$n" >"$S/count"
    outcome="$(echo "$FAKE_OUTCOMES" | cut -d' ' -f"$n")"
    path="" request=""
    while [ $# -gt 0 ]; do
      case "$1" in
        -f) case "$2" in path=*) path="${2#path=}" ;; request=*) request="${2#request=}" ;; esac; shift ;;
      esac
      shift
    done
    [ "$outcome" = refused ] && { echo "could not create workflow dispatch event" >&2; exit 1; }
    [ "$outcome" = lost ] && exit 0
    printf '{"databaseId":%s,"displayTitle":"E2E %s path (%s)","headSha":"%s","url":"https://github.test/runs/%s","conclusion":"%s"}\n' \
      "$((100 + n))" "$path" "$request" "${FAKE_HEAD_SHA:-$SHA}" "$((100 + n))" "$outcome" >>"$S/runs"
    ;;
  "run list")
    jq -s '[.[] | {databaseId, displayTitle, headSha, url}] | reverse' "$S/runs" 2>/dev/null || echo '[]' ;;
  "run view")
    id="$3"
    polls=$(($(cat "$S/polls-$id" 2>/dev/null || echo 0) + 1))
    echo "$polls" >"$S/polls-$id"
    if [ "$polls" -lt 2 ]; then
      jq -c --argjson id "$id" 'select(.databaseId == $id) | {status: "in_progress", conclusion: "", url}' "$S/runs"
    else
      jq -c --argjson id "$id" 'select(.databaseId == $id) | {status: "completed", conclusion, url}' "$S/runs"
    fi ;;
  *) echo "fake gh: unexpected $*" >&2; exit 1 ;;
esac
EOF
chmod 0755 "$FAKEBIN/gh"

SHA_MAIN=0123456789abcdef0123456789abcdef01234567

# dispatch NAME OUTCOMES [VAR=VALUE...]: run the script; output in $OUT, exit code in $RC.
dispatch() {
  local name="$1" outcomes="$2"
  shift 2
  STATE="$TMP_ROOT/$name"
  mkdir -p "$STATE"
  : >"$STATE/runs"
  OUT="$(env PATH="$FAKEBIN:$PATH" FAKE_STATE="$STATE" FAKE_OUTCOMES="$outcomes" GH_TOKEN=fake \
    REPO=Kubernetix-AI/deploy REF=ci/e2e-gates SHA="$SHA_MAIN" REQUEST=777.1 \
    E2E_POLL_SECONDS=0 E2E_FIND_TRIES=3 E2E_WAIT_TRIES=5 "$@" bash "$REPO_ROOT/scripts/e2e-dispatch.sh" 2>&1)"
  RC=$?
}

expect() { # NAME CONDITION...
  local name="$1"
  shift
  if "$@"; then pass "$name"; else fail_test "$name" "rc=$RC" "output: $OUT" "calls: $(cat "$STATE/calls" 2>/dev/null)"; fi
}

echo "# both paths pass"
dispatch ok "success success"
expect "both paths passing passes" [ "$RC" -eq 0 ]
expect "the build path passes" contains "$OUT" "PASS build path: https://github.test/runs/101"
expect "the image path passes" contains "$OUT" "PASS image path: https://github.test/runs/102"
expect "runs are started on the ref with the path and a request ID" \
  grep -qxF "workflow run e2e.yml --repo Kubernetix-AI/deploy --ref ci/e2e-gates -f path=build -f request=777.1.build.1" "$STATE/calls"
# shellcheck disable=SC2016 # $1 is the inner shell's argument
expect "the image path starts only after the build path finished" \
  bash -c '[ "$(grep -n "path=image" "$1/calls" | cut -d: -f1)" -gt "$(grep -n "run view 101" "$1/calls" | tail -n 1 | cut -d: -f1)" ]' _ "$STATE"

echo "# a published release of the Action"
dispatch smoke "success success" ACTION_REF=v1.2.0
expect "the post-publish smoke passes the Action's ref on" \
  grep -qxF "workflow run e2e.yml --repo Kubernetix-AI/deploy --ref ci/e2e-gates -f path=image -f request=777.1.image.1 -f action-ref=v1.2.0" "$STATE/calls"

echo "# failures"
dispatch fail "failure success"
expect "a failed path fails the run" [ "$RC" -eq 1 ]
expect "a failed path links its run" contains "$OUT" "FAIL build path: the run ended failure: https://github.test/runs/101"
expect "the other path still runs" contains "$OUT" "PASS image path"

dispatch cancelled "cancelled success success"
expect "a cancelled run is started again" [ "$RC" -eq 0 ]
expect "a cancelled run says why it starts again" contains "$OUT" "was cancelled"
expect "the second try has its own request ID" grep -qF "request=777.1.build.2" "$STATE/calls"

dispatch always-cancelled "cancelled cancelled cancelled success"
expect "a run cancelled three times fails" contains "$OUT" "FAIL build path: cancelled 3 times"

dispatch moved "success success" FAKE_HEAD_SHA=fedcba9876543210fedcba9876543210fedcba98
expect "a run of another commit fails" [ "$RC" -eq 1 ]
expect "a run of another commit says which" contains "$OUT" "FAIL build path: ci/e2e-gates is at fedcba987654 now, not 0123456789ab"

dispatch lost "lost success"
expect "a run that never shows up fails" contains "$OUT" "FAIL build path: GitHub didn't show the run"

dispatch refused "refused success"
expect "a refused dispatch fails" contains "$OUT" "FAIL build path: couldn't start the run"

dispatch missing "success success" REF=
expect "REF is required" [ "$RC" -eq 2 ]

finish
