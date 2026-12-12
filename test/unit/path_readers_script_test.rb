# frozen_string_literal: true

require "test_helper"
require Rails.root.join("script/path_readers.rb").to_s

# script/path_readers.rb: the tests that read a changed file off disk, which
# neither test tier saw by what a test loads (bug-20261212-f76e75d2).
class PathReadersScriptTest < ActiveSupport::TestCase
  SCRIPT = Rails.root.join("script/path_readers.rb").to_s

  context "A path a test names" do
    should "be every plain Rails.root.join string, and no interpolated one" do
      # Written as JOIN so this file does not itself read as reading them.
      source = <<~'RUBY'.gsub("JOIN", "join")
        A = Rails.root.JOIN("app/components/x/x.scss")
        B = Dir[Rails.root.JOIN("app/{components,interfaces}/**/*.scss")]
        C = Rails.root.JOIN("#{dir}/y.scss")
        D = Rails.root.JOIN("app", "views")
      RUBY

      assert_equal(["app/components/x/x.scss", "app/{components,interfaces}/**/*.scss"], PathReaders.paths_named(source))
    end

    should "reach what its glob matches, across any number of directories" do
      glob = "app/{components,interfaces}/**/*.scss"

      assert(PathReaders.reaches?(glob, "app/components/a.scss"))
      assert(PathReaders.reaches?(glob, "app/interfaces/modulation/components/card/card.scss"))
      assert_not(PathReaders.reaches?(glob, "app/javascript/src/styles/a.scss"))
      assert_not(PathReaders.reaches?(glob, "app/components/a.rb"))
    end

    should "reach itself and what is under it, and not a sibling sharing its prefix" do
      assert(PathReaders.reaches?("bin/chanbooru-deploy", "bin/chanbooru-deploy"))
      assert_not(PathReaders.reaches?("bin/chanbooru-deploy", "bin/chanbooru-deploy-old"))
      assert(PathReaders.reaches?("app/views", "app/views/posts/index.html.erb"))
      assert_not(PathReaders.reaches?("app/views", "app/viewsx/a.erb"))
    end
  end

  context "The tests that read a changed file" do
    should "map each test to the changed paths it reads, and leave out the rest" do
      Dir.mktmpdir("path-readers-", Rails.root.join("tmp").to_s) do |dir|
        reader = File.join(dir, "reader_test.rb")
        bystander = File.join(dir, "bystander_test.rb")
        File.write(reader, 'Dir[Rails.root.JOIN("app/{components,interfaces}/**/*.scss")]'.gsub("JOIN", "join"))
        File.write(bystander, 'Rails.root.JOIN("bin/other")'.gsub("JOIN", "join"))

        changed = ["app/interfaces/m/components/c/c.scss", "app/models/post.rb"]

        assert_equal({ reader => ["app/interfaces/m/components/c/c.scss"] }, PathReaders.readers(changed, tests: [reader, bystander]))
      end
    end

    # The incident: a new component stylesheet, and the test that refuses a
    # literal pill radius in one, which neither tier chose.
    should "name formant_tokens_test for a component stylesheet, in the real tree" do
      out, err, status = Open3.capture3(RbConfig.ruby, SCRIPT, stdin_data: "app/interfaces/modulation/components/modulation_post_card_component/modulation_post_card_component.scss\n", chdir: Rails.root.to_s)

      assert(status.success?, "the script failed: #{err}")
      assert_includes(out.lines.map(&:chomp), "test/unit/formant_tokens_test.rb\tapp/interfaces/modulation/components/modulation_post_card_component/modulation_post_card_component.scss")
    end

    should "refuse to answer outside a checkout rather than answer nothing" do
      Dir.mktmpdir("path-readers-", Rails.root.join("tmp").to_s) do |dir|
        _out, err, status = Open3.capture3(RbConfig.ruby, SCRIPT, stdin_data: "app/x.scss\n", chdir: dir)

        assert_not(status.success?)
        assert_match(/FAIL: no test files.*\nfix:/m, err)
      end
    end
  end
end
