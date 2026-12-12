# frozen_string_literal: true

require "test_helper"

# FOURIER'S GUIDE (coordinator #1142; Developer 2026-12-12,
# q-guide-first-visit). The posts list and a post's page each carry a guide
# button for their tour, with how the viewer left it, so the script offers a
# never-seen tour once by itself and resumes a paused one where it stopped.
# What the script does with these is test/javascript/fourier_guide_model.
class FourierGuideTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user)
    @post = create(:post)
  end

  def guide(tour)
    css_select("button.mod-guide-button[data-guide-tour='#{tour}']").sole
  end

  context "the posts list" do
    should "carry the guide button with no state for a viewer who never saw the tour" do
      get_auth posts_path(preset: "modulation"), @user

      assert_response :success
      button = guide("posts_index")
      assert_equal("null", button["data-guide-state"])
      assert_equal("true", button["data-guide-searchable"])
      assert(button.key?("hidden"), "the script shows it")
    end

    should "carry a paused tour's step" do
      ModulationSetting.record!(@user, nil, "tours" => { "posts_index" => { "at" => 4 }})
      get_auth posts_path(preset: "modulation"), @user

      assert_equal({ "at" => 4 }, JSON.parse(guide("posts_index")["data-guide-state"]))
    end

    # Signed out, production draws the sign-in line in place of the search
    # (MembersOnly.default_deny?), so the tour's step is about that line.
    should "say when the page draws the sign-in line in place of the search" do
      MembersOnly.stubs(:default_deny?).returns(true)
      get posts_path(preset: "modulation")

      assert_response :success
      assert_select ".modgal-signin", 1
      assert_equal("false", guide("posts_index")["data-guide-searchable"])
    end

    should "draw the button even when the search finds nothing" do
      get_auth posts_path(preset: "modulation", tags: "no_post_has_this_tag"), @user

      assert_response :success
      guide("posts_index")
    end

    should "not draw it on the classic interface" do
      get_auth posts_path(preset: "historical"), @user
      assert_select "button.mod-guide-button", 0
    end
  end

  context "a post's page" do
    should "carry the guide button with how the viewer left its tour" do
      ModulationSetting.record!(@user, nil, "tours" => { "post_view" => "skipped" })
      get_auth post_path(@post, preset: "modulation"), @user

      assert_response :success
      assert_equal("skipped", JSON.parse(guide("post_view")["data-guide-state"]))
    end
  end

  should "save a paused step through the settings route, for a signed-out viewer too" do
    patch modulation_settings_path, params: { tours: { post_view: { at: 2 }}}, as: :json
    assert_response :success

    get post_path(@post, preset: "modulation")
    assert_equal({ "at" => 2 }, JSON.parse(guide("post_view")["data-guide-state"]))
  end
end
