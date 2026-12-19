# frozen_string_literal: true

# A live settings file for a test (Danbooru::LiveSettings): named through
# FOURIER_LIVE_SETTINGS, in a folder of its own, removed in teardown.
module LiveSettingsHelper
  # Production's values on 2026-12-19, in the shape the file holds them.
  LIVE_SETTINGS = {
    "retired_sections" => %w[comments forum_topics forum_posts notes],
    "restricted_tags" => %w[loli shota],
    "extra_video_pix_fmts" => %w[yuv420p10le yuv444p],
    "frame_ancestor_origins" => %w[https://tc.41chan.net https://build.tc.41chan.net],
    "gate3_matrix_posts_enforced" => true,
    "enable_signup" => false,
    "signup_requires_token" => true,
    "logout_page_retired" => true,
    "default_user_level" => "member",
    "full_browsing_level" => "member",
    "deleted_post_visibility_level" => "admin",
    "status_page_visibility_level" => "admin",
    "restricted_browsing_per_page" => 20,
    "default_experience_preset" => "modulation",
    "contact_page_html" => "<p>Email the admin.</p>",
    "importer_posts_create_rate_limit" => { "per_minute" => 120, "burst" => 120 },
    "importer_uploads_create_rate_limit" => { "per_minute" => 96, "burst" => 120 },
    "importer_artist_commentaries_write_rate_limit" => { "per_minute" => 120, "burst" => 120 },
  }.freeze

  def name_live_settings_file
    @live_settings_dir = Dir.mktmpdir("live-settings")
    @live_settings_path = File.join(@live_settings_dir, "settings.yml")
    @live_settings_was = ENV.fetch("FOURIER_LIVE_SETTINGS", nil)
    ENV["FOURIER_LIVE_SETTINGS"] = @live_settings_path
    Danbooru::LiveSettings.reset!
  end

  def unname_live_settings_file
    ENV["FOURIER_LIVE_SETTINGS"] = @live_settings_was
    Danbooru::LiveSettings.reset!
    FileUtils.rm_rf(@live_settings_dir) if @live_settings_dir
  end

  # Each write is a new file moved into place, as an editor that saves by
  # rename does: a new inode, so no edit is missed within one clock tick.
  # A Hash is merged over LIVE_SETTINGS; a String is written as it is.
  def write_live_settings(changes = {})
    text = changes.is_a?(String) ? changes : LIVE_SETTINGS.merge(changes).to_yaml
    File.write("#{@live_settings_path}.new", text)
    File.rename("#{@live_settings_path}.new", @live_settings_path)
  end
end
