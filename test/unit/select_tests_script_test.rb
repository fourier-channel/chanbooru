# frozen_string_literal: true

require "test_helper"

# script/select_tests.rb: the selected deploy tier's choice of tests
# (coordinator #604). Each rule is asked of a small made-up map; the files it
# names need not exist, except the always-run set, which is the real one.
class SelectTestsScriptTest < ActiveSupport::TestCase
  SCRIPT = Rails.root.join("script/select_tests.rb").to_s
  ALWAYS = File.read(SCRIPT)[/^ALWAYS = %w\[(.*?)\]/m, 1].split.freeze
  MODEL_TEST = "test/unit/thing_test.rb"
  VIEW_TEST = "test/functional/things_controller_test.rb"
  BROWSER_TEST = "test/system/thing_test.rb"
  FORK = (ALWAYS + [MODEL_TEST, VIEW_TEST, BROWSER_TEST]).freeze
  MAP = {
    "commit" => "abc123",
    "built" => "2026-12-07T18:00:00Z",
    "tests" => (ALWAYS + [BROWSER_TEST]).index_with { [] }.merge(
      MODEL_TEST => ["app/models/thing.rb"],
      VIEW_TEST => ["app/models/thing.rb", "app/controllers/things_controller.rb", "app/views/things/show.html.erb"],
    ),
  }.freeze

  def select(changed, map: MAP, fork: FORK, chdir: Rails.root.to_s)
    out, err, status = Open3.capture3(RbConfig.ruby, SCRIPT, stdin_data: JSON.generate({ map: map, changed: changed, fork_tests: fork }), chdir: chdir)
    assert(status.success?, "the selector failed: #{err}")
    JSON.parse(out)
  end

  def fired(verdict)
    verdict["rules"].select { it["fired"] }.pluck("rule")
  end

  should "run the tests whose map entry holds a changed file, and the always-run set" do
    verdict = select(["app/views/things/show.html.erb"])

    assert_equal("selected", verdict["tier"])
    assert_equal((ALWAYS + [VIEW_TEST]).sort, verdict["list"])
    assert_equal([verdict["list"].size, FORK.size], [verdict["tests"], verdict["of"]])
    assert_equal({ "commit" => "abc123", "built" => "2026-12-07T18:00:00Z" }, verdict["map"])
    assert_equal(%w[always_run covered], fired(verdict))
  end

  should "run every test reaching a file two tests share" do
    assert_includes(select(["app/models/thing.rb"])["list"], MODEL_TEST)
    assert_includes(select(["app/models/thing.rb"])["list"], VIEW_TEST)
  end

  should "run the whole suite, naming the file, when a changed file is in no map entry" do
    verdict = select(["app/views/things/show.html.erb", "app/logical/unreached.rb"])

    assert_equal("full", verdict["tier"])
    assert_equal([], verdict["list"])
    unplaced = verdict["rules"].find { it["rule"] == "unplaced" }
    assert(unplaced["fired"])
    assert_includes(unplaced["why"], "app/logical/unreached.rb")
  end

  should "run a changed test file, and not one deleted" do
    verdict = select([MODEL_TEST, "test/unit/deleted_test.rb"])

    assert_includes(verdict["list"], MODEL_TEST)
    assert_not_includes(verdict["list"], "test/unit/deleted_test.rb")
    assert_includes(fired(verdict), "changed_tests")
  end

  should "run a test file the map has no entry for" do
    verdict = select(["docs/notes.md"], fork: FORK + ["test/unit/new_thing_test.rb"])

    assert_includes(verdict["list"], "test/unit/new_thing_test.rb")
    assert_includes(fired(verdict), "unmapped_tests")
  end

  should "run only the always-run set for docs, the JS suite's files and the recordings" do
    verdict = select(["docs/notes.md", "app/interfaces/modulation/README.md", "test/javascript/thing.test.js", "test/files/interface_parity/restricted/index.json"])

    assert_equal("selected", verdict["tier"])
    assert_equal(ALWAYS.sort, verdict["list"])
    assert_equal(%w[always_run js_suite recordings inert], fired(verdict))
  end

  should "run the browser tests for a stylesheet or a font" do
    verdict = select(["app/interfaces/modulation/stylesheets/skin.scss", "public/fonts/thing.woff2"])

    assert_equal((ALWAYS + [BROWSER_TEST]).sort, verdict["list"])
    assert_includes(fired(verdict), "assets")
  end

  # bug-20261212-f76e75d2: a component stylesheet reached formant_tokens_test,
  # which reads every one off disk and loads none, so no rule chose it.
  should "run a test that reads a changed file off disk" do
    reader = "test/unit/formant_tokens_test.rb"
    mapped = MAP.merge("tests" => MAP["tests"].merge(reader => []))
    verdict = select(["app/interfaces/modulation/components/modulation_post_card_component/modulation_post_card_component.scss"], map: mapped, fork: FORK + [reader])

    assert_equal("selected", verdict["tier"])
    assert_not_includes(fired(verdict), "unmapped_tests")
    assert_includes(verdict["list"], reader)
    assert_includes(fired(verdict), "reads_off_disk")
    assert_includes(verdict["rules"].find { it["rule"] == "reads_off_disk" }["why"], reader)
  end

  context "on the real test files" do
    # Every test file here, each with a map entry, so no test is chosen for
    # being unmapped and the readers rule alone answers.
    setup do
      @fork = (FORK + Dir.chdir(Rails.root) { Dir["test/**/*_test.rb"] }).uniq
      @map = MAP.merge("tests" => @fork.index_with { [] }.merge(MAP["tests"].except(*ALWAYS, BROWSER_TEST)))
    end

    # #4644: the deploy script is in no map entry, and the deploy-tier run
    # before the booru-0101 release went full for it alone.
    should "run the tests that name bin/chanbooru-deploy, and the always-run set, for that file alone" do
      verdict = select(["bin/chanbooru-deploy"], map: @map, fork: @fork)
      reader = "test/unit/chanbooru_deploy_runner_test.rb"

      assert_equal("selected", verdict["tier"])
      assert_includes(verdict["list"], reader)
      assert_empty(ALWAYS - verdict["list"])
      assert_not_includes(verdict["list"], MODEL_TEST)
      assert_not_includes(fired(verdict), "unplaced")
      assert_includes(fired(verdict), "reads_off_disk")
    end

    # post_room_links_grant_no_access_test greps every app file as text, so
    # it reads this one too; a glob places nothing.
    should "run the whole suite for a file no test names, even one a glob reads" do
      verdict = select(["app/logical/unreached.rb"], map: @map, fork: @fork)

      assert_equal("full", verdict["tier"])
      assert_equal([], verdict["list"])
      assert_includes(verdict["rules"].find { it["rule"] == "unplaced" }["why"], "app/logical/unreached.rb")
    end
  end

  should "run the whole suite for test data, which no map entry holds" do
    assert_equal("full", select(["test/files/jpg/thing.jpg"])["tier"])
  end

  should "fail, naming them, when the always-run set names a file that is gone" do
    Dir.mktmpdir("select-tests-test-") do |dir|
      _, err, status = Open3.capture3(RbConfig.ruby, SCRIPT, stdin_data: JSON.generate({ map: MAP, changed: [], fork_tests: FORK }), chdir: dir)

      assert_not(status.success?)
      assert_match(%r{always-run set names test files that are gone: test/functional/interface_parity_test.rb}, err)
    end
  end
end
