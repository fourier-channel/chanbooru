# frozen_string_literal: true

# THE TESTS THAT READ A CHANGED FILE OFF DISK (bug-20261212-f76e75d2).
#
# Both test tiers choose tests by what a test LOADS: the commit tier by name
# and class (script/change-tests.sh), the deploy tier by the coverage map
# (script/select_tests.rb). A test that reads source files as text -- the
# stylesheet token checks, the script tests, the completeness checklist --
# loads none of them, so neither tier knew it reached them. On 2026-12-12 a
# new component stylesheet wrote a literal 999px pill radius; the commit gate
# passed GO and only the full deploy run's formant_tokens_test refused it.
#
# The derivation: every Rails.root.join("...") a test file writes with one
# plain string is a path that test reads.
#   - a glob (* ? [ {) reaches every path it matches, `**/` spanning any
#     number of directories (File.fnmatch, FNM_PATHNAME | FNM_EXTGLOB);
#   - a plain path reaches itself, and everything under it when it names a
#     directory.
# Not derived, and said here rather than guessed: an interpolated string
# ("#{dir}/x"), a join of several arguments, and a glob called on a
# directory held in a constant (ROOT.glob("*/components")) -- that last
# still reaches its files through the directory the constant names.
#
#   ruby script/path_readers.rb < changed-paths    prints "<test>\t<path>"
#                                                  per reach, in the checkout
module PathReaders
  # One plain string argument; an interpolation is not a path we can name.
  JOIN = /Rails\.root\.join\("([^"\#]+)"\)/
  GLOB = /[*?\[{]/

  module_function

  def paths_named(source)
    source.scan(JOIN).flatten.uniq
  end

  def reaches?(named, path)
    if named.match?(GLOB)
      File.fnmatch?(named, path, File::FNM_PATHNAME | File::FNM_EXTGLOB)
    else
      path == named || path.start_with?("#{named.delete_suffix("/")}/")
    end
  end

  # {test file => [changed paths it reads]}, for the tests that read any.
  def readers(changed, tests:)
    tests.filter_map do |test|
      named = paths_named(File.read(test))
      hits = changed.select { |path| named.any? { reaches?(it, path) } }
      [test, hits] if hits.any?
    end.to_h
  end
end

if $PROGRAM_NAME == __FILE__
  changed = $stdin.read.split("\n").reject(&:empty?)
  tests = Dir["test/**/*_test.rb"]
  abort "FAIL: no test files under test/ here (#{Dir.pwd})\nfix:  run from the checkout's root" if tests.empty?
  PathReaders.readers(changed, tests: tests).each do |test, paths|
    paths.each { puts "#{test}\t#{it}" }
  end
end
