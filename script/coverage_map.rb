# frozen_string_literal: true

# Merges the coverage map's per-process records into the map
# (test/coverage_map_recorder.rb says what a record is; script/run-tests.sh
# runs this after a passing full run and keeps the result on the host).
#
#   ruby script/coverage_map.rb <records dir> <commit> <built, ISO 8601>
#
# Prints the map as JSON:
#   {"version": 1, "commit": sha, "built": time, "tests": {test file => [app files]}}
# and fails, naming why, when there is no record to merge: a map of nothing
# would send every change to "in no map entry", which is safe, but it would
# also say a full run happened that recorded nothing.
require "json"

VERSION = 1

dir, commit, built = ARGV
abort "usage: ruby script/coverage_map.rb <records dir> <commit> <built>" unless dir && commit && built

records = Dir.glob(File.join(dir, "worker-*.json"))
abort "FAIL: no coverage records in #{dir}; the run wrote none (is COVERAGE_MAP_DIR reaching the tests?)" if records.empty?

tests = records.map { JSON.parse(File.read(it)) }
               .reduce({}) { |all, one| all.merge(one) { |_, a, b| a | b } }
               .transform_values(&:sort)
               .sort.to_h

puts JSON.generate({ version: VERSION, commit: commit, built: built, tests: tests })
