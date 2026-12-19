require "test_helper"

# The live settings at the door a request comes through (Danbooru::LiveSettings;
# coordinator #2464): an edit to the file changes the next response, with no
# reload in between.
class LiveSettingsRequestsTest < ActionDispatch::IntegrationTest
  include LiveSettingsHelper

  setup do
    name_live_settings_file
    @member = create(:user)
  end

  teardown { unname_live_settings_file }

  # The functional suite runs in the historical preset with nothing retired;
  # each test's file starts there.
  def write(changes = {})
    write_live_settings({ "default_experience_preset" => "historical", "retired_sections" => [] }.merge(changes))
  end

  should "retire a section on the next request when the file lists it, and bring it back when it does not" do
    write
    get_auth "/notes.json", @member
    assert_response :success

    write("retired_sections" => %w[notes])
    get_auth "/notes.json", @member
    assert_response 404

    write
    get_auth "/notes.json", @member
    assert_response :success
  end

  should "send the file's frame ancestors on the next response" do
    write("frame_ancestor_origins" => %w[https://tc.41chan.net])
    get root_path
    assert_equal "frame-ancestors 'self' https://tc.41chan.net", response.headers["Content-Security-Policy"]

    write("frame_ancestor_origins" => %w[https://tc.41chan.net https://build.tc.41chan.net])
    get root_path
    assert_equal "frame-ancestors 'self' https://tc.41chan.net https://build.tc.41chan.net", response.headers["Content-Security-Policy"]
  end

  # Developer, 2026-12-19 (q-live-bad-file): keep the last good copy, loudly.
  should "keep serving the last good copy while the file is broken, with the /up lamp red until it is fixed" do
    write
    get_auth "/notes.json", @member
    assert_response :success
    get rails_health_check_path
    assert_response 204

    write("retired_sections" => "notes")
    get_auth "/notes.json", @member
    assert_response :success, "the last good copy, with nothing retired, is still in force"
    get rails_health_check_path
    # A health document in the shape coherence's http probe reads (as
    # fourier-auth's /healthz): the chanbooru-up lamp goes red with its detail.
    assert_response 200
    assert_equal "red", response.parsed_body["status"]
    check = response.parsed_body["checks"].sole
    assert_equal %w[live-settings red], check.values_at("id", "level")
    assert_match(/\Asettings\.yml: retired_sections must be a list of words with no spaces; the last good copy is in force\. Fix: /, check["detail"])
    assert_no_match(%r{/fourier-config|#{Regexp.escape(@live_settings_dir)}|"notes"}, response.body, "the lamp names no path and no value; the log does")

    write("retired_sections" => %w[notes])
    get rails_health_check_path
    assert_response 204
    get_auth "/notes.json", @member
    assert_response 404
  end

  should "refuse every request in a process that has loaded no good copy" do
    write("retired_sections" => "notes")
    assert_raises(Danbooru::LiveSettings::Error) { get_auth "/notes.json", @member }
  end
end
