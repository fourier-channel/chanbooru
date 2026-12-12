# frozen_string_literal: true

require "test_helper"

# The gallery's tag pop (coordinator #1138, Developer 2026-12-12): a post's
# tags opening when the pointer rests on its card are a switch beside the
# wheel's, off by default, remembered like every Modulation view choice.
class TagPopSettingTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user)
  end

  should "default to off" do
    assert_equal(false, ModulationSetting.defaults["tag_pop"])
    assert_equal(false, ModulationSetting.for_viewer(@user)["tag_pop"])
  end

  should "be remembered for a signed-in viewer, and forgotten again" do
    method_authenticated(:patch, modulation_settings_path, @user, params: { tag_pop: true }, as: :json)
    assert_response :success
    assert_equal(true, response.parsed_body["tag_pop"])
    assert_equal(true, ModulationSetting.find_by!(user_id: @user.id).tag_pop)

    method_authenticated(:patch, modulation_settings_path, @user, params: { tag_pop: false }, as: :json)
    assert_equal(false, ModulationSetting.find_by!(user_id: @user.id).tag_pop)
  end

  should "be kept in the session for a signed-out viewer" do
    patch modulation_settings_path, params: { tag_pop: true }, as: :json
    patch modulation_settings_path, params: { wheel_scroll: true }, as: :json

    assert_equal(true, response.parsed_body["tag_pop"])
    assert_equal(0, ModulationSetting.count)
  end

  should "reach the gallery's switch" do
    create(:post, tag_string: "tagpop_seen")
    ModulationSetting.record!(@user, nil, { "tag_pop" => true })
    get_auth posts_path(preset: "modulation"), @user

    assert_response :success
    assert_select ".modgal-switches button[data-act=grid-tagpop][aria-checked=true]"
  end
end
