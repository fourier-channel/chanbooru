require "test_helper"

# The booru's live settings (Danbooru::LiveSettings; Developer, 2026-12-19,
# coordinator #2464): values that change are re-read from a file on the box,
# so changing one needs no restart, and a broken file is refused loudly
# while the last good copy stays in force.
class LiveSettingsTest < ActiveSupport::TestCase
  include LiveSettingsHelper

  setup { name_live_settings_file }
  teardown { unname_live_settings_file }

  def assert_refused(pattern)
    error = assert_raises(Danbooru::LiveSettings::Error) { Danbooru.config.retired_sections }
    assert_match(pattern, error.message)
    assert_match(/Fix: /, error.message, "every refusal names its fix")
  end

  context "a file of live settings" do
    should "answer Danbooru.config, each value in the shape its callers use" do
      write_live_settings

      assert_equal %w[comments forum_topics forum_posts notes], Danbooru.config.retired_sections
      assert_equal %w[loli shota], Danbooru.config.restricted_tags
      assert_equal false, Danbooru.config.enable_signup?
      assert_equal true, Danbooru.config.gate3_matrix_posts_enforced?
      assert_equal User::Levels::MEMBER, Danbooru.config.default_user_level
      assert_equal User::Levels::ADMIN, Danbooru.config.status_page_visibility_level
      assert_equal 20, Danbooru.config.restricted_browsing_per_page
      assert_equal "modulation", Danbooru.config.default_experience_preset
      assert_equal({ per_minute: 120.0, burst: 120 }, Danbooru.config.importer_posts_create_rate_limit)
    end

    should "see every live setting change with no reload" do
      write_live_settings
      assert_equal %w[comments forum_topics forum_posts notes], Danbooru.config.retired_sections

      changes = {
        "retired_sections" => %w[comments],
        "restricted_tags" => %w[loli shota toddlercon],
        "extra_video_pix_fmts" => %w[yuv420p12le],
        "frame_ancestor_origins" => %w[https://tc.41chan.net],
        "gate3_matrix_posts_enforced" => false,
        "enable_signup" => true,
        "signup_requires_token" => false,
        "logout_page_retired" => false,
        "default_user_level" => "restricted",
        "full_browsing_level" => "gold",
        "deleted_post_visibility_level" => "moderator",
        "status_page_visibility_level" => "owner",
        "restricted_browsing_per_page" => 40,
        "default_experience_preset" => "historical",
        "contact_page_html" => "<p>Ask in the help room.</p>",
        "importer_posts_create_rate_limit" => { "per_minute" => 60, "burst" => 30 },
        "importer_uploads_create_rate_limit" => { "per_minute" => 48.5, "burst" => 60 },
        "importer_artist_commentaries_write_rate_limit" => { "per_minute" => 30, "burst" => 10 },
      }
      assert_equal Danbooru::LiveSettings::SCHEMA.keys.sort, changes.keys.sort, "the test changes every live setting"
      write_live_settings(changes)

      assert_equal %w[comments], Danbooru.config.retired_sections
      assert_equal %w[loli shota toddlercon], Danbooru.config.restricted_tags
      assert_equal %w[yuv420p12le], Danbooru.config.extra_video_pix_fmts
      assert_equal %w[https://tc.41chan.net], Danbooru.config.frame_ancestor_origins
      assert_equal false, Danbooru.config.gate3_matrix_posts_enforced?
      assert_equal true, Danbooru.config.enable_signup?
      assert_equal false, Danbooru.config.signup_requires_token?
      assert_equal false, Danbooru.config.logout_page_retired?
      assert_equal User::Levels::RESTRICTED, Danbooru.config.default_user_level
      assert_equal User::Levels::GOLD, Danbooru.config.full_browsing_level
      assert_equal User::Levels::MODERATOR, Danbooru.config.deleted_post_visibility_level
      assert_equal User::Levels::OWNER, Danbooru.config.status_page_visibility_level
      assert_equal 40, Danbooru.config.restricted_browsing_per_page
      assert_equal "historical", Danbooru.config.default_experience_preset
      assert_equal "<p>Ask in the help room.</p>", Danbooru.config.contact_page_html
      assert_equal({ per_minute: 60.0, burst: 30 }, Danbooru.config.importer_posts_create_rate_limit)
      assert_equal({ per_minute: 48.5, burst: 60 }, Danbooru.config.importer_uploads_create_rate_limit)
      assert_equal({ per_minute: 30.0, burst: 10 }, Danbooru.config.importer_artist_commentaries_write_rate_limit)
    end

    should "reach the code that uses a setting, not only the config" do
      write_live_settings
      importer = create(:approver_user)
      assert_equal User::Levels::MEMBER, User.new.level
      assert_equal 120.0 / 60, PostPolicy.new(importer, Post.new).rate_limit_for_create[:rate]

      write_live_settings("default_user_level" => "restricted", "importer_posts_create_rate_limit" => { "per_minute" => 30, "burst" => 5 })

      assert_equal User::Levels::RESTRICTED, User.new.level, "a new account's level is the file's"
      limit = PostPolicy.new(importer, Post.new).rate_limit_for_create
      assert_equal [30.0 / 60, 5], limit.values_at(:rate, :burst), "the importer's bucket is the file's"
    end

    # fourier-sampling #2515: an in-place write of the same length inside one
    # timestamp tick leaves size, mtime and inode as they were.
    should "see a same-length edit in place that leaves the file's stamp as it was" do
      write_live_settings("restricted_browsing_per_page" => 20)
      assert_equal 20, Danbooru.config.restricted_browsing_per_page
      before = File.stat(@live_settings_path)
      File.write(@live_settings_path, File.read(@live_settings_path).sub("restricted_browsing_per_page: 20", "restricted_browsing_per_page: 40"))
      File.utime(before.atime, before.mtime, @live_settings_path)
      after = File.stat(@live_settings_path)
      assert_equal [before.size, before.mtime, before.ino], [after.size, after.mtime, after.ino], "fixture: the stamp did not move"

      assert_equal 40, Danbooru.config.restricted_browsing_per_page
    end

    should "leave a setting that is not live as it was" do
      ENV["FOURIER_LIVE_SETTINGS"] = nil
      before = Danbooru.config.app_name
      ENV["FOURIER_LIVE_SETTINGS"] = @live_settings_path
      write_live_settings

      assert_equal before, Danbooru.config.app_name
    end

    should "check a candidate file without using it" do
      write_live_settings
      candidate = File.join(@live_settings_dir, "candidate.yml")
      File.write(candidate, LIVE_SETTINGS.merge("restricted_browsing_per_page" => 0).to_yaml)

      error = assert_raises(Danbooru::LiveSettings::Error) { Danbooru::LiveSettings.check!(candidate) }
      assert_match(/restricted_browsing_per_page is 0, and it must be a whole number above 0/, error.message)
      assert_equal 20, Danbooru.config.restricted_browsing_per_page, "the file in use is untouched"
    end
  end

  # A process that has loaded no good copy has nothing to keep in force, so
  # it refuses, naming the fault and the fix: the booru does not start on a
  # broken file.
  context "a broken file in a process that has loaded none" do
    should "refuse when the file is missing" do
      assert_refused(/settings\.yml cannot be read \(ENOENT\)/)
    end

    should "refuse when the file is not YAML" do
      write_live_settings("retired_sections: [comments\n")
      assert_refused(/is not valid YAML/)
    end

    should "refuse a name that is not a live setting" do
      write_live_settings("max_concurrency" => 8)
      assert_refused(/names max_concurrency, not a live setting/)
    end

    should "refuse a file that lacks a live setting, rather than fall back to the default" do
      write_live_settings(LIVE_SETTINGS.except("retired_sections").to_yaml)
      assert_refused(/lacks retired_sections; every live setting is in the file/)
    end

    should "refuse a value of the wrong shape, naming the shape" do
      write_live_settings("restricted_tags" => "loli shota")
      assert_refused(/restricted_tags is "loli shota", and it must be a list of words/)

      write_live_settings("default_user_level" => "wizard")
      assert_refused(/default_user_level is "wizard", and it must be a user level name/)

      write_live_settings("importer_posts_create_rate_limit" => { "per_minute" => 0, "burst" => 5 })
      assert_refused(/importer_posts_create_rate_limit is .* and it must be a mapping with per_minute/)

      write_live_settings("frame_ancestor_origins" => %w[http://tc.41chan.net])
      assert_refused(/frame_ancestor_origins is .* and it must be a list of https origins/)
    end
  end

  # Developer, 2026-12-19 (q-live-bad-file): keep the last good copy, loudly.
  # A running booru keeps every value of the last file that loaded, the fault
  # is named in the log and on /up, and the check command fails, until the
  # file is fixed.
  context "a broken file after a good one" do
    setup do
      write_live_settings
      assert_equal LIVE_SETTINGS["retired_sections"], Danbooru.config.retired_sections
      assert_nil Danbooru::LiveSettings.fault
    end

    should "keep the last good copy in force, name the fault, and take the file again once it is fixed" do
      write_live_settings("enable_signup" => "yes", "restricted_browsing_per_page" => 40)

      assert_equal false, Danbooru.config.enable_signup?, "the last good value, not the broken file's"
      assert_equal 20, Danbooru.config.restricted_browsing_per_page, "no value of a broken file is used"
      assert_match(/enable_signup is "yes", and it must be true or false\. Fix: /, Danbooru::LiveSettings.fault)

      write_live_settings("restricted_browsing_per_page" => 40)

      assert_nil Danbooru::LiveSettings.fault
      assert_equal 40, Danbooru.config.restricted_browsing_per_page, "fixing the file is the whole fix, no restart"
    end

    should "give the lamp the fault and the fix, with no path and no value" do
      write_live_settings("restricted_tags" => "loli shota")

      lamp = Danbooru::LiveSettings.lamp
      assert_match(/\Asettings\.yml: restricted_tags must be a list of words with no spaces; the last good copy is in force\. Fix: correct the file against its canon in fourier-basis/, lamp)
      assert_no_match(/#{Regexp.escape(@live_settings_dir)}|loli/, lamp)
      assert_match(/#{Regexp.escape(@live_settings_path)}: restricted_tags is "loli shota"/, Danbooru::LiveSettings.fault, "the log's fault names both")

      write_live_settings
      assert_nil Danbooru::LiveSettings.lamp
    end

    should "keep the last good copy while the file is missing" do
      File.delete(@live_settings_path)

      assert_equal LIVE_SETTINGS["retired_sections"], Danbooru.config.retired_sections
      assert_match(/settings\.yml cannot be read \(ENOENT\)\. Fix: restore it/, Danbooru::LiveSettings.fault)
      assert_match(/\Asettings\.yml cannot be read \(ENOENT\); the last good copy is in force\. Fix: /, Danbooru::LiveSettings.lamp)
    end

    should "say so in the log once for each fault, not on every read" do
      Rails.logger.expects(:error).with(regexp_matches(/\[live_settings\] .*enable_signup is "yes".*the last good copy stays in force/)).once
      write_live_settings("enable_signup" => "yes")

      3.times { Danbooru.config.enable_signup? }
      Danbooru::LiveSettings.fault
    end

    should "fail the check command while the file is broken" do
      Danbooru::LiveSettings.check!

      write_live_settings("enable_signup" => "yes")
      error = assert_raises(Danbooru::LiveSettings::Error) { Danbooru::LiveSettings.check! }
      assert_match(/enable_signup is "yes"/, error.message)
    end
  end

  context "with no file named" do
    should "answer as before" do
      ENV["FOURIER_LIVE_SETTINGS"] = nil
      assert_equal Danbooru::Configuration.new.retired_sections, Danbooru.config.retired_sections
      assert_nil Danbooru::LiveSettings.fault
    end
  end
end
