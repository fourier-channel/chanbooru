# frozen_string_literal: true

require "test_helper"

# script/coverage_map.rb: merges the coverage map's per-process records into
# the map the selected deploy tier reads (coordinator #604).
class CoverageMapScriptTest < ActiveSupport::TestCase
  SCRIPT = Rails.root.join("script/coverage_map.rb").to_s

  def run_script(*args)
    out, err, status = Open3.capture3(RbConfig.ruby, SCRIPT, *args)
    [out, err, status]
  end

  setup do
    @dir = Dir.mktmpdir("coverage-map-test-")
  end

  teardown do
    FileUtils.rm_rf(@dir)
  end

  should "merge every process's record into one map, a test file's app files unioned" do
    File.write(File.join(@dir, "worker-1.json"), JSON.generate({ "test/unit/a_test.rb" => ["app/models/a.rb"], "test/unit/b_test.rb" => ["app/models/b.rb"] }))
    File.write(File.join(@dir, "worker-2.json"), JSON.generate({ "test/unit/a_test.rb" => ["app/views/a/show.html.erb", "app/models/a.rb"] }))

    out, err, status = run_script(@dir, "abc123", "2026-12-07T18:00:00Z")

    assert(status.success?, err)
    map = JSON.parse(out)
    assert_equal({ "version" => 1, "commit" => "abc123", "built" => "2026-12-07T18:00:00Z" }, map.except("tests"))
    assert_equal({ "test/unit/a_test.rb" => ["app/models/a.rb", "app/views/a/show.html.erb"], "test/unit/b_test.rb" => ["app/models/b.rb"] }, map["tests"])
  end

  should "fail, naming why, when the run wrote no record" do
    out, err, status = run_script(@dir, "abc123", "2026-12-07T18:00:00Z")

    assert_not(status.success?)
    assert_empty(out)
    assert_match(/no coverage records in/, err)
  end
end
