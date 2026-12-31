# frozen_string_literal: true

# THE SELECTED DEPLOY TIER'S CHOICE (Developer, 2026-12-06, coordinator #604):
# the tests a change reaches, by the coverage map, plus a fixed always-run
# set. script/select-tests.sh gathers the inputs and hands them here; this
# decides, and never narrows past what it can account for: a changed file it
# cannot place makes the whole suite run, said by name.
#
# stdin, JSON:
#   {"map": {"commit", "built", "tests": {test file => [app files]}},
#    "changed": [paths changed since the last deploy stamp],
#    "fork_tests": [every test file the full tier runs]}
# stdout, JSON:
#   {"tier": "selected" | "full", "tests": n, "of": N, "map": {"commit", "built"},
#    "rules": [{"rule", "fired", "why"}], "list": [test files, when selected]}
#
# What a changed path selects, in this order:
#   - a test file: itself, if the full tier runs it (one deleted runs nothing);
#   - inert: docs/, .vscode/, .github/, any .md -- nothing any test or deploy
#     runs;
#   - the JS suite's own files (test/javascript/): nothing more, the JS suite
#     runs whole in every tier;
#   - the interface recordings (test/files/interface_parity/): the always-run
#     set, which holds them;
#   - a stylesheet, script, font or image outside test/: the browser (system)
#     tests and the always-run set, which holds the page recordings;
#   - anything else: every test whose map entry holds it.
# And whatever the kind: every test that reads the changed file off disk
# (script/path_readers.rb), which no test loads and so no map holds. A file
# in no map entry that a test names by its exact path is placed by that test
# (bin/chanbooru-deploy, which its script tests run); a glob or a directory
# reads a file as text among many (post_room_links_grant_no_access_test
# greps every app file) and places nothing. A file in no entry and named by
# no test is a file no test is known to reach, and the whole suite runs.
# Every test file the full tier runs that has no map entry (added since the
# map was built) runs too.
#
# The gate (coherence) checks the rest from git alone: changes to the runtime,
# schema, config and test machinery force the whole suite before this runs
# (coherence.gate.yaml `deploy_full_when:`), as do a stale or foreign map and
# a selection of nothing.
require "json"
require_relative "path_readers"

# The always-run set: the page recordings, the outside-site guard, and the
# security refusals -- jail, restricted, purge, sign-in, Login Help, uploads and
# fetches.
# A file listed here that is gone is an error: a set that quietly shrinks is
# the confident green this tier must never become.
ALWAYS = %w[
  test/functional/interface_parity_test.rb
  test/functional/interface_privacy_test.rb
  test/unit/interface_completeness_test.rb
  test/unit/outside_site_helper_test.rb
  test/functional/fourier_jail_controller_test.rb
  test/functional/fourier_jail_gate3_test.rb
  test/functional/banished_tag_jail_test.rb
  test/functional/jail_tag_only_by_the_jail_test.rb
  test/functional/jailed_tag_names_hidden_test.rb
  test/functional/untagged_jailed_hidden_test.rb
  test/functional/restricted_posts_flag_test.rb
  test/unit/session_loader_test.rb
  test/functional/junk_purge_test.rb
  test/functional/matrix_account_test.rb
  test/functional/sessions_controller_test.rb
  test/functional/login_help_controller_test.rb
  test/functional/uploads_controller_test.rb
  test/functional/posting_accounts_test.rb
  test/functional/source_fetch_test.rb
].freeze

INERT = %r{\A(?:docs/|\.vscode/|\.github/)|\.md\z}
JS_SUITE = %r{\Atest/javascript/}
RECORDINGS = %r{\Atest/files/interface_parity/}
ASSET = /\.(?:js|mjs|cjs|ts|scss|sass|css|woff2?|ttf|otf|svg|png|jpe?g|gif|webp|ico|ogg|wav|mp3)\z/
BROWSER_TESTS = %r{\Atest/system/}

def rule(name, paths, why)
  { rule: name, fired: paths.any?, why: paths.any? ? format(why, n: paths.size, first: paths.first(3).join(", ")) : "" }
end

input = JSON.parse($stdin.read)
map = input.fetch("map")
covered = map.fetch("tests")
fork_tests = input.fetch("fork_tests")
changed = input.fetch("changed")

missing = ALWAYS.reject { File.exist?(it) }
abort "FAIL: the always-run set names test files that are gone: #{missing.join(", ")}\nfix:  replace each with the test that now covers it, in ALWAYS in script/select_tests.rb" if missing.any?

tests, rest = changed.partition { it.end_with?("_test.rb") }
inert, rest = rest.partition { it.match?(INERT) }
js_suite, rest = rest.partition { it.match?(JS_SUITE) }
recordings, rest = rest.partition { it.match?(RECORDINGS) }
assets, rest = rest.partition { !it.start_with?("test/") && it.match?(ASSET) }
reached = rest.to_h { |path| [path, covered.select { |_, files| files.include?(path) }.keys] } # rubocop:disable Rails/IndexWith -- plain Ruby here, no ActiveSupport
# A fork test absent from disk reads nothing; the run itself reports it.
read_by = PathReaders.readers(recordings + assets + rest, tests: fork_tests.select { File.file?(it) })
named_by = read_by.keys.to_h { |test| [test, PathReaders.paths_named(File.read(test))] } # rubocop:disable Rails/IndexWith -- plain Ruby here, no ActiveSupport
unplaced = reached.select { |path, by| by.empty? && named_by.values.none? { it.include?(path) } }.keys

changed_tests = tests & fork_tests
unmapped_tests = fork_tests - covered.keys
browser = assets.any? ? fork_tests.grep(BROWSER_TESTS) : []
chosen = (ALWAYS + changed_tests + unmapped_tests + browser + reached.values.flatten).uniq
readers = read_by.keys - chosen
list = (chosen + readers).select { fork_tests.include?(it) }.sort

rules = [
  { rule: "always_run", fired: true, why: "#{ALWAYS.size} files: the page recordings, the outside-site guard, and the jail, restricted, purge, sign-in, Login Help, upload and fetch refusals" },
  rule("changed_tests", changed_tests, "%<n>d changed test file(s): %<first>s"),
  rule("unmapped_tests", unmapped_tests, "%<n>d test file(s) with no map entry (added since the map was built): %<first>s"),
  rule("covered", reached.values.flatten.uniq, "%<n>d test file(s) whose map entry holds a changed file"),
  rule("reads_off_disk", readers, "%<n>d test file(s) that read a changed file off disk, chosen by no other rule: %<first>s"),
  rule("assets", assets, "%<n>d stylesheet, script, font or image file(s), so the browser tests and page recordings run: %<first>s"),
  rule("js_suite", js_suite, "%<n>d JS suite file(s); the JS suite runs whole in every tier: %<first>s"),
  rule("recordings", recordings, "%<n>d interface recording file(s); the recordings are in the always-run set: %<first>s"),
  rule("inert", inert, "%<n>d file(s) no test or deploy runs: %<first>s"),
  rule("unplaced", unplaced, "%<n>d changed file(s) in no map entry and named by no test that reads it off disk, so no test is known to reach them and the whole suite runs: %<first>s"),
]

verdict = {
  tier: unplaced.any? ? "full" : "selected",
  tests: unplaced.any? ? 0 : list.size,
  of: fork_tests.size,
  map: map.slice("commit", "built"),
  rules: rules,
  list: unplaced.any? ? [] : list,
}
puts JSON.generate(verdict)
