#!/usr/bin/env bash
#
# Run the tests this FORK owns -- the ones that cover code we changed.
#
# WHY NOT THE WHOLE SUITE. It tests upstream code this fork did not change, and
# most of it stands on outside sites no test contacts (operator ruling
# 2026-11-24): those are listed in test/files/outside_not_run.txt and not run.
#
# The list is DERIVED, not maintained. A hand-written manifest goes stale the
# first time somebody adds a test and forgets -- and it already had: it named
# matrix_signin_frameability_test.rb, deleted weeks ago. `upstream/master...HEAD`
# is relative to the merge base, so upstream advancing does not change it, and
# it picks up upstream tests we MODIFIED as well as ones we added.
#
# THE FULL TIER (Developer, 2026-12-06, coordinator #604). A commit runs
# script/change-tests.sh, what the change touches. A deploy runs the tests the
# change since the last deploy reaches, by the coverage map, plus an always-run
# set (script/select-tests.sh); this runs instead when that cannot account for
# the change, and nightly (`coherence gate --nightly`). Every run of it that
# passes on a clean tree rewrites the coverage map. The rules are written once,
# in coherence.gate.yaml. The full upstream suite still matters before an
# upstream merge.
set -uo pipefail
cd "$(git rev-parse --show-toplevel)"

if ! git rev-parse --verify --quiet upstream/master >/dev/null; then
  echo "FAIL: no upstream/master ref, so the fork's own tests cannot be derived."
  echo "fix:  git remote add upstream https://github.com/danbooru/danbooru.git && git fetch upstream"
  exit 2
fi

# THE WORKING TREE COUNTS TOO. The list came from committed history alone, so
# a test file written for a change -- the gate's whole reason to run before
# the commit -- was invisible to it until after the commit it was meant to
# guard (found 2026-09-25: a new functional test sat outside a green gate).
# Changed and untracked test files are added to what the commits derive.
mapfile -t FILES < <({
  git diff --name-only upstream/master...HEAD -- 'test/'
  git diff --name-only HEAD -- 'test/'
  git ls-files --others --exclude-standard -- 'test/'
} | grep '_test\.rb$' | sort -u || true)

# An empty list must never run zero tests and report success. That is the exact
# shape of the confident green this whole gate exists to prevent.
if [ "${#FILES[@]}" -eq 0 ]; then
  echo "FAIL: derived zero fork-owned test files. Refusing to report a pass on nothing."
  echo "fix:  check that upstream/master is fetched and the merge base is sane:"
  echo "      git merge-base upstream/master HEAD"
  exit 2
fi

# Files can be deleted on this branch while still appearing in the diff.
EXISTING=()
for f in "${FILES[@]}"; do [ -f "$f" ] && EXISTING+=("$f"); done
if [ "${#EXISTING[@]}" -eq 0 ]; then
  echo "FAIL: every derived test file is missing from the worktree."
  exit 2
fi

echo "running ${#EXISTING[@]} fork-owned test file(s) of ${#FILES[@]} derived"
printf '  %s\n' "${EXISTING[@]}"
echo

# --list: the derivation, without the run.
[ "${1:-}" = "--list" ] && exit 0

# The run, its dev-image check and its timing are script/run-tests.sh's,
# shared with the commit gate. Every full run writes each test class's time,
# so the next budget is set from a measurement.
COVERAGE_MAP=1 TEST_TIER="${TEST_TIER:-full}" TEST_TIMING="${TEST_TIMING:-${XDG_STATE_HOME:-$HOME/.local/state}/chanbooru/fork-test-timing.tsv}" exec bash script/run-tests.sh "${EXISTING[@]}"
