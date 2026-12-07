#!/usr/bin/env bash
#
# THE SELECTED DEPLOY TIER (Developer, 2026-12-06, coordinator #604): the
# tests a change reaches, plus a fixed always-run set, in place of the whole
# suite. The whole suite still runs nightly, and whenever this cannot account
# for a change.
#
#   bash script/select-tests.sh          choose (coherence.gate.yaml deploy_select)
#   bash script/select-tests.sh --run    run the chosen list (deploy_selected)
#
# Choosing. `coherence gate --deploy` runs this with COHERENCE_DEPLOY_BASE, the
# last deploy-gate stamp below HEAD, and COHERENCE_SELECTION, where the verdict
# goes (posts #606/#608). The change is every file differing from the stamp
# to HEAD; the fork set is script/fork-tests.sh's; the map is the last full
# run's (script/run-tests.sh). script/select_tests.rb decides, in the test
# container, which has the Ruby. Coherence then checks what it can from git
# alone and runs the whole suite on any doubt: this can only ever widen a run.
#
# Running. deploy_selected is given COHERENCE_TEST_LIST, the list this wrote,
# and runs exactly those through script/run-tests.sh (which adds the JS suite
# and the load and lint checks, as in every tier).
set -uo pipefail
cd "$(git rev-parse --show-toplevel)"

STATE="${XDG_STATE_HOME:-$HOME/.local/state}/chanbooru"
MAP_FILE="${COVERAGE_MAP_FILE:-$STATE/coverage-map.json}"
LIST_FILE="${SELECTED_TESTS_FILE:-$STATE/selected-tests.txt}"

if [ "${1:-}" = "--run" ]; then
  if [ -z "${COHERENCE_TEST_LIST:-}" ] || [ ! -s "$COHERENCE_TEST_LIST" ]; then
    echo "FAIL: no selected test list (COHERENCE_TEST_LIST is '${COHERENCE_TEST_LIST:-}')."
    echo "fix:  run the deploy gate, which chooses first: coherence gate --deploy --repo chanbooru"
    exit 2
  fi
  mapfile -t TESTS < "$COHERENCE_TEST_LIST"
  echo "running ${#TESTS[@]} selected test file(s) from $COHERENCE_TEST_LIST"
  TEST_TIER=selected exec bash script/run-tests.sh "${TESTS[@]}"
fi

: "${COHERENCE_DEPLOY_BASE:?FAIL: COHERENCE_DEPLOY_BASE is not set; coherence gate --deploy sets it}"
: "${COHERENCE_SELECTION:?FAIL: COHERENCE_SELECTION is not set; coherence gate --deploy sets it}"

if [ ! -s "$MAP_FILE" ]; then
  echo "FAIL: no coverage map at $MAP_FILE, so no change can be placed."
  echo "fix:  a full run writes it: bash script/fork-tests.sh (the nightly does, every day)"
  exit 2
fi

if ! CHANGED="$(git diff --name-only "$COHERENCE_DEPLOY_BASE" HEAD)"; then
  echo "FAIL: git diff --name-only $COHERENCE_DEPLOY_BASE HEAD failed."
  exit 2
fi
if ! FORK="$(bash script/fork-tests.sh --list | awk '/^  / { print $1 }')" || [ -z "$FORK" ]; then
  echo "FAIL: the fork set could not be derived (bash script/fork-tests.sh --list)."
  exit 2
fi

COMPOSE=(docker compose -f docker-compose.dev.yaml)
if ! VERDICT="$(jq -n --slurpfile map "$MAP_FILE" --arg changed "$CHANGED" --arg fork "$FORK" \
                  '{map: $map[0], changed: ($changed | split("\n") | map(select(length > 0))),
                    fork_tests: ($fork | split("\n") | map(select(length > 0)))}' \
                | "${COMPOSE[@]}" exec -T test ruby script/select_tests.rb)"; then
  echo "FAIL: script/select_tests.rb did not choose (above)."
  echo "fix:  is the test container up? bin/dev up -d test"
  exit 2
fi

mkdir -p "$(dirname "$LIST_FILE")"
jq -r '.list[]' <<< "$VERDICT" > "$LIST_FILE"
jq --arg list "$LIST_FILE" '.list = $list' <<< "$VERDICT" > "$COHERENCE_SELECTION"

jq -r '"\(.tier): \(.tests) of \(.of) test files; map \(.map.commit[0:12]) built \(.map.built)",
       (.rules[] | "  \(.rule) \(if .fired then "FIRED" else "did not fire" end)\(if .why != "" then ": " + .why else "" end)")' \
   <<< "$VERDICT"
