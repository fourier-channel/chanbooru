# frozen_string_literal: true

# THE COVERAGE MAP, for the selected deploy tier (Developer, 2026-12-06,
# coordinator #604): which app files each test file runs, so a deploy can run
# the tests a change reaches instead of the whole suite.
#
# Off unless COVERAGE_MAP_DIR is set, which only a full run does
# (script/fork-tests.sh through script/run-tests.sh); the selected tier never
# writes a map. Started before the app loads, so every app file is seen:
#
#   - Ruby files, by Coverage's line counters;
#   - views, partials, layouts and component templates too: ActionView and
#     ViewComponent compile a template with module_eval under its own path,
#     and Coverage counts eval'd code (`eval: true`). Render notifications
#     name every template rendered as well, in case a compile ever stops
#     passing its path.
#
# Per test: the counters are cleared before setup and read after teardown, so
# a test is credited with what its setup, body and teardown ran, and a file
# loaded once by the first test that needed it is credited to that test. Each
# test process writes one JSON file, {test file => [app files]}, into
# COVERAGE_MAP_DIR; script/coverage_map.rb merges them into the map.
module CoverageMapRecorder
  DIR = ENV.fetch("COVERAGE_MAP_DIR", "")
  ROOT = "#{File.expand_path("..", __dir__)}/"
  # Files a change can reach a test through (a script a test loads in-process
  # included; one it runs as a subprocess is not seen). test/ itself is not: a
  # changed test file runs because it changed.
  APP = %r{\A(?:app|config|lib|db|script)/}
  RENDERS = %w[render_template.action_view render_partial.action_view render_layout.action_view render_collection.action_view].freeze

  class << self
    attr_accessor :written_by

    def records
      @records ||= Hash.new { |h, k| h[k] = Set.new }
    end

    def rendered
      @rendered ||= Set.new
    end
  end

  def self.enabled?
    !DIR.empty?
  end

  def self.start!
    require "coverage"
    require "json"
    require "fileutils"
    Coverage.start(lines: true, eval: true)
  end

  # Called once ActiveSupport is loaded.
  def self.install!
    RENDERS.each do |event|
      ActiveSupport::Notifications.subscribe(event) do |*, payload|
        rendered << payload[:identifier] if payload[:identifier].is_a?(String)
      end
    end
    ActiveSupport.on_load(:active_support_test_case) { include CoverageMapRecorder }
    Minitest.after_run { write }
  end

  def self.app_path(path)
    return nil unless path.start_with?(ROOT)

    relative = path.delete_prefix(ROOT)
    relative if relative.match?(APP)
  end

  def self.ran(result)
    result.filter_map { |path, cov| app_path(path) if cov.is_a?(Hash) && cov[:lines]&.any? { it.to_i > 0 } }
  end

  # The test file a test lives in: where its method was defined, or failing
  # that (a method inherited from a helper) where its class was.
  def self.test_file(test)
    located = [test.method(test.name).source_location&.first, Object.const_source_location(test.class.name.to_s)&.first]
    located.compact.map { app_or_test(it) }.find { it&.end_with?("_test.rb") }
  rescue NameError
    nil
  end

  def self.app_or_test(path)
    path.delete_prefix(ROOT) if path.start_with?(ROOT)
  end

  # One file per process: a parallel worker writes at its teardown, a serial
  # run after it ends.
  def self.write
    return if records.empty? || written_by == Process.pid

    self.written_by = Process.pid
    FileUtils.mkdir_p(DIR)
    data = records.transform_values { it.to_a.sort }
    File.write(File.join(DIR, "worker-#{Process.pid}.json"), JSON.generate(data))
  end

  def before_setup
    Coverage.result(stop: false, clear: true)
    CoverageMapRecorder.rendered.clear
    super
  end

  def after_teardown
    super
  ensure
    file = CoverageMapRecorder.test_file(self)
    if file
      ran = CoverageMapRecorder.ran(Coverage.result(stop: false, clear: true))
      views = CoverageMapRecorder.rendered.filter_map { CoverageMapRecorder.app_path(it) }
      CoverageMapRecorder.records[file].merge(ran).merge(views)
    end
  end
end

CoverageMapRecorder.start! if CoverageMapRecorder.enabled?
