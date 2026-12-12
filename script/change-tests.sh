#!/usr/bin/env bash
#
# THE COMMIT GATE: the tests this change touches, derived from the change.
#
# WHY NOT THE FORK SET. script/fork-tests.sh runs every test file the fork owns,
# 343 files and over 70 minutes (2026-12-07). A commit gate that long stops
# being run. So a commit runs this, minutes, and the deploy gate (`coherence
# gate --deploy`, coherence.gate.yaml) catches what this misses before
# production does. The cost is accepted: the branch can go red between deploys.
#
# DERIVED, NEVER A KEPT LIST -- and from the change, never from memory of it:
#   1. the change is every file differing from the branch's upstream: commits
#      not pushed, the working tree, and untracked files;
#   2. a changed test file runs;
#   3. a changed code file runs the tests named after it (user.rb ->
#      user_test.rb anywhere under test/, a script -> its _script_test.rb, a
#      view directory -> its controller's test), and the tests that name a
#      class it defines -- or, in config/danbooru_default_config.rb, a setting
#      the change touches -- unless that name is so widely used it chooses
#      nothing (TOO_WIDE), which is said by name;
#      and a change to an interface, to an upstream page one draws, or to the
#      recordings themselves, runs the interface recordings
#      (INTERFACE_RECORDINGS);
#      and, whatever the file, the tests that read it off disk -- by a path
#      or a glob they pass to Rails.root.join (script/path_readers.rb, asked
#      in the test container) -- which load nothing a name or class finds;
#   4. a change to what EVERY test stands on -- the runtime, the schema, the
#      test helpers and factories, the application base classes -- cannot be
#      narrowed, so it runs the fork set instead;
#   5. a fixed smoke set always runs, and a smoke file that is gone FAILS:
#      a smoke set that quietly shrinks is the confident green this prevents;
#   6. the JS suite (test/javascript, node --test) runs whole in both tiers
#      (script/run-tests.sh), so a JS test, or a module one imports, is covered.
# A code file nothing maps to is printed by name. No test was chosen for it:
# the deploy gate runs every fork test, but none is known to reach it.
#
#   bash script/change-tests.sh          derive and run
#   bash script/change-tests.sh --list   the derivation, without the run
set -uo pipefail
cd "$(git rev-parse --show-toplevel)"

LIST_ONLY=""
[ "${1:-}" = "--list" ] && LIST_ONLY=1

# The base controller, the retired sections and the error pages: 92 test
# seconds measured 2026-10-24 (~/.local/state/chanbooru/fork-test-timing.tsv). Not
# anonymous_default_deny_test.rb, the widest net and 924 of them on its own;
# the deploy gate runs it.
SMOKE=(
  test/functional/application_controller_test.rb
  test/functional/fourier_retired_sections_test.rb
  test/functional/error_page_test.rb
)
# A class named in more test files than this is too common to choose by.
TOO_WIDE=25
# What an interface change reaches (rule 3, below).
INTERFACE_RECORDINGS=(
  test/functional/interface_parity_test.rb
  test/functional/interface_privacy_test.rb
  test/unit/interface_completeness_test.rb
)

BASE="$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null)" || {
  echo "FAIL: the branch $(git branch --show-current) has no upstream, so the change cannot be derived."
  echo "fix:  git branch --set-upstream-to=origin/chanbooru"
  exit 2
}

MISSING=()
for f in "${SMOKE[@]}"; do [ -f "$f" ] || MISSING+=("$f"); done
if [ "${#MISSING[@]}" -gt 0 ]; then
  echo "FAIL: the smoke set names test files that are gone:"
  printf '  %s\n' "${MISSING[@]}"
  echo "fix:  replace each with the test that now covers what it did, in SMOKE in $0"
  exit 2
fi

mapfile -t CHANGED < <({
  git diff --name-only "$BASE"...HEAD
  git diff --name-only HEAD
  git ls-files --others --exclude-standard
} | sort -u)

# Rule 4: what every test stands on. Matched as path prefixes.
# shellcheck source=script/chanbooru-runtime-files.sh
source script/chanbooru-runtime-files.sh
EVERYTHING=("${RUNTIME_FILES[@]}" db/ test/test_helper.rb test/test_helpers/
  test/factories/ test/fourier_database_guard.rb config/application.rb
  config/environments/ config/initializers/ app/models/application_record.rb
  app/controllers/application_controller.rb app/policies/application_policy.rb
  app/components/application_component.rb app/views/layouts/
  app/interfaces/modulation/views/layouts/)
for f in "${CHANGED[@]}"; do
  for p in "${EVERYTHING[@]}"; do
    if [[ "$f" == "$p" || ( "$p" == */ && "$f" == "$p"* ) || "$f" == "$p"/* ]]; then
      echo "$f is under what every test stands on ($p), so this change cannot be narrowed: running the fork set."
      [ -n "$LIST_ONLY" ] && exec bash script/fork-tests.sh --list
      exec bash script/fork-tests.sh
    fi
  done
done

# Every test file by basename, once: the map rule 3 looks names up in.
declare -A BY_NAME=()
while IFS= read -r t; do BY_NAME[${t##*/}]+="$t "; done \
  < <(git ls-files -- ':(glob)test/**/*_test.rb'; git ls-files --others --exclude-standard -- ':(glob)test/**/*_test.rb')

TESTS=() UNMAPPED=() WIDE=()
add_named() { local n; for n in "$@"; do [ -n "${BY_NAME[$n]:-}" ] && TESTS+=(${BY_NAME[$n]}); done; }
# The tests that name a word, unless so many do that the word chooses nothing.
add_naming() {
  local src="$1" w hits; shift
  for w in "$@"; do
    mapfile -t hits < <(git grep -lw -- "$w" -- ':(glob)test/**/*_test.rb')
    if [ "${#hits[@]}" -gt "$TOO_WIDE" ]; then
      WIDE+=("$w (in $src) is named in ${#hits[@]} test files")
    else
      TESTS+=("${hits[@]}")
    fi
  done
}
for f in "${CHANGED[@]}"; do
  case "$f" in
    test/*_test.rb) [ -f "$f" ] && TESTS+=("$f"); continue ;;
    test/javascript/*) continue ;;
    *.md|docs/*|LICENSE*|.vscode/*) continue ;;
  esac
  before=${#TESTS[@]}
  base="${f##*/}" stem="${base%%.*}"
  stem="${stem//-/_}"
  case "$f" in
    app/*|lib/*|script/*|bin/*) add_named "${stem}_test.rb" "${stem}_script_test.rb" ;;
  esac
  # An interface's views override upstream's by path (app/interfaces/<name>/
  # views/posts/show.html.erb draws posts/show), so they map the same way.
  if [[ "$f" == app/views/* || "$f" == app/interfaces/*/views/* ]]; then
    dir="${f#app/views/}" dir="${dir#app/interfaces/*/views/}" dir="${dir%/*}"
    add_named "${dir##*/}_controller_test.rb"
  fi
  # The interface recordings (stage 1 of the Modulation interfaces): every
  # surface an interface carves, drawn for every viewer under both interfaces
  # and held byte for byte. A change to an interface, to its registry or
  # resolver, to an upstream page an interface draws, or to the recordings
  # themselves reaches them, and no test is named after any of those files: a
  # carve gated on the controller's test alone never compared a byte.
  if [[ "$f" == app/interfaces/* || "$f" == app/logical/interface.rb || "$f" == app/logical/interface_resolver.rb ||
        "$f" == test/files/interface_parity/* ]] ||
     { [[ "$f" == app/views/* ]] && compgen -G "app/interfaces/*/views/${f#app/views/}" >/dev/null; }; then
    TESTS+=("${INTERFACE_RECORDINGS[@]}")
  fi
  if [[ "$f" == *.rb && -f "$f" ]]; then
    mapfile -t words < <(grep -oP '^\s*(class|module)\s+\K[A-Z][A-Za-z0-9_:]*' "$f" | sed 's/.*:://' | sort -u)
    add_naming "$f" "${words[@]}"
  fi
  # The site's settings are one file of methods, and the fork changes it more
  # than any other config: the settings the change touches are the names.
  if [[ "$f" == config/danbooru_default_config.rb ]]; then
    mapfile -t words < <(git diff "$BASE" -- "$f" | grep -oP '^[+-]\s*def \K\w+' | sort -u)
    add_naming "$f" "${words[@]}"
  fi
  # A module the JS suite imports is covered by it; the suite always runs.
  if [[ "$f" == app/javascript/* || "$f" == app/interfaces/*/javascript/* ]] && git grep -qF -- "$f" -- test/javascript; then
    continue
  fi
  if [ "${#TESTS[@]}" -eq "$before" ]; then
    UNMAPPED+=("$f")
  fi
done

# Rule 3, the tests that read a changed file off disk (bug-20261212-f76e75d2:
# a component stylesheet reached formant_tokens_test, and nothing chose it).
# Asked of every changed file but the tests themselves; a file one reads is
# no longer unmapped.
if ! READS="$(printf '%s\n' "${CHANGED[@]}" | { grep -v '_test\.rb$' || true; } \
              | docker compose -f docker-compose.dev.yaml exec -T test ruby script/path_readers.rb)"; then
  echo "FAIL: script/path_readers.rb did not answer (above), so the tests that read a changed file off disk are unknown."
  echo "fix:  is the test container up? bin/dev up -d test"
  exit 2
fi
if [ -n "$READS" ]; then
  mapfile -t READERS < <(cut -f1 <<< "$READS" | sort -u)
  TESTS+=("${READERS[@]}")
  mapfile -t UNMAPPED < <(printf '%s\n' "${UNMAPPED[@]}" | grep . | grep -vxFf <(cut -f2 <<< "$READS"))
fi

mapfile -t FOR_CHANGE < <(printf '%s\n' "${TESTS[@]}" | grep . | sort -u)
mapfile -t RUN < <(printf '%s\n' "${FOR_CHANGE[@]}" "${SMOKE[@]}" | grep . | sort -u)
for t in "${RUN[@]}"; do [ -f "$t" ] || { echo "FAIL: derived $t, which does not exist."; exit 2; }; done
# Unreachable while the smoke set stands, and kept for the day it does not.
if [ "${#RUN[@]}" -eq 0 ]; then
  echo "FAIL: derived zero test files. Refusing to report a pass on nothing."
  exit 2
fi

echo "the change: ${#CHANGED[@]} file(s) differ from $BASE"
echo "running ${#RUN[@]} test file(s): ${#FOR_CHANGE[@]} for the change, and the ${#SMOKE[@]} of the smoke set; and the whole JS suite"
printf '  %s\n' "${RUN[@]}"
if [ -n "$READS" ]; then
  echo "read off disk by a test (each chose that test):"
  awk -F'\t' '{ printf "  %s reads %s\n", $1, $2 }' <<< "$READS"
fi
if [ "${#WIDE[@]}" -gt 0 ]; then
  echo "too widely named to choose tests by (over $TOO_WIDE files each):"
  printf '  %s\n' "${WIDE[@]}"
fi
if [ "${#UNMAPPED[@]}" -gt 0 ]; then
  echo "changed, and no test maps to them -- none was chosen; the deploy gate runs every fork test, but none is known to reach these:"
  printf '  %s\n' "${UNMAPPED[@]}"
fi
echo

[ -n "$LIST_ONLY" ] && exit 0
TEST_TIER="${TEST_TIER:-commit}" exec bash script/run-tests.sh "${RUN[@]}"
