# frozen_string_literal: true

require "test_helper"

# The booru's tag pill border (Developer, 2026-12-09, Board
# q-booru-pill-border-setting: "It becomes a toggle setting for the booru
# custom layouts"; look from #611). Soft tiles by default; borders on is the
# compact outline. Remembered like every Modulation view choice, and put on
# the page as body[data-mod-tag-border] so every pill on it follows.
class TagBorderSettingTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user)
  end

  should "default to soft tiles, the border off" do
    assert_equal(false, ModulationSetting.defaults["tag_border"])
    assert_equal(false, ModulationSetting.for_viewer(@user)["tag_border"])
  end

  should "be remembered for a signed-in viewer, and forgotten again" do
    method_authenticated(:patch, modulation_settings_path, @user, params: { tag_border: true }, as: :json)
    assert_response :success
    assert_equal(true, response.parsed_body["tag_border"])
    assert_equal(true, ModulationSetting.find_by!(user_id: @user.id).tag_border)

    method_authenticated(:patch, modulation_settings_path, @user, params: { tag_border: false }, as: :json)
    assert_equal(false, ModulationSetting.find_by!(user_id: @user.id).tag_border)
  end

  should "be kept in the session for a signed-out viewer" do
    patch modulation_settings_path, params: { tag_border: true }, as: :json
    patch modulation_settings_path, params: { wheel_scroll: true }, as: :json

    assert_equal(true, response.parsed_body["tag_border"])
    assert_equal(0, ModulationSetting.count)
  end

  should "put the viewer's choice on every Modulation page, off by default" do
    get_auth posts_path(preset: "modulation"), @user
    assert_select "body[data-mod-tag-border=off]"

    ModulationSetting.record!(@user, nil, { "tag_border" => true })
    get_auth posts_path(preset: "modulation"), @user
    assert_select "body[data-mod-tag-border=on]"

    patch modulation_settings_path, params: { tag_border: true }, as: :json
    get posts_path(preset: "modulation")
    assert_select "body[data-mod-tag-border=on]", nil, "a signed-out viewer's choice did not reach the page"
  end

  should "leave the classic interface alone" do
    ModulationSetting.record!(@user, nil, { "tag_border" => true })
    get_auth posts_path(preset: "historical"), @user

    assert_select "body[data-mod-tag-border]", count: 0
  end
end
