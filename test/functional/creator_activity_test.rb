require "test_helper"

# The creator lamps' re-read (/modulation/creator_activity). The landing
# carousel asks about every creator its rows credit, which can be far more than
# the post page's handful.
class CreatorActivityTest < ActionDispatch::IntegrationTest
  context "the creator activity endpoint" do
    should "answer for as many names as a landing page carries, not only twenty" do
      create(:artist_tag, name: "late_artist")
      as(create(:user)) { create(:post, tag_string: "late_artist") }
      names = (1..30).map { |i| "artist_#{i}" } + ["late_artist"]

      get_auth modulation_creator_activity_path(tags: names.join(","), format: :json), create(:user)

      assert_response :success
      assert_equal ["late_artist"], response.parsed_body["active"]
    end

    should "answer only for artist tags, whoever asks" do
      create(:artist_tag, name: "drawn_artist")
      create(:tag, name: "plain_word", category: Tag.categories.general)
      create(:tag, name: "some_show", category: Tag.categories.copyright)
      as(create(:user)) { create(:post, tag_string: "drawn_artist plain_word some_show") }

      get_auth modulation_creator_activity_path(tags: "plain_word,some_show,drawn_artist", format: :json), create(:user)

      assert_response :success
      assert_equal ["drawn_artist"], response.parsed_body["active"]
    end

    context "asked by a signed-out visitor" do
      setup do
        create(:artist_tag, name: "featured_one")
        create(:artist_tag, name: "unfeatured_one")
        LandingCategory.create!(LandingCategory::DEFAULTS.find { it[:key] == "featured" }.merge(enabled: true, tags: %w[featured_one]))
        as(create(:user)) { create(:post, tag_string: "featured_one unfeatured_one", rating: "g") }
      end

      should "answer only for the creators the front page features" do
        get modulation_creator_activity_path(tags: "featured_one,unfeatured_one", format: :json)

        assert_response :success
        assert_equal ["featured_one"], response.parsed_body["active"]
      end

      should "answer for nobody once the featured row is switched off" do
        LandingCategory.find_by!(key: "featured").update!(enabled: false)

        get modulation_creator_activity_path(tags: "featured_one,unfeatured_one", format: :json)

        assert_response :success
        assert_equal [], response.parsed_body["active"]
      end
    end

    context "when the only recent post is rated Explicit" do
      setup do
        create(:artist_tag, name: "late_explicit")
        LandingCategory.create!(LandingCategory::DEFAULTS.find { it[:key] == "featured" }.merge(enabled: true, tags: %w[late_explicit]))
        as(create(:user)) { create(:post, tag_string: "late_explicit", rating: "e") }
      end

      should "not light the lamp for a viewer in safe mode" do
        # As production runs: a signed-out visitor is in safe mode there.
        Danbooru.config.stubs(:anonymous_default_deny?).returns(true)
        get modulation_creator_activity_path(tags: "late_explicit", format: :json)
        assert_equal [], response.parsed_body["active"], "a signed-out visitor is in safe mode"

        get_auth modulation_creator_activity_path(tags: "late_explicit", format: :json), create(:user, enable_safe_mode: true)
        assert_equal [], response.parsed_body["active"], "a member who chose safe mode"
      end

      should "light it for a member who sees Explicit posts" do
        get_auth modulation_creator_activity_path(tags: "late_explicit", format: :json), create(:user)

        assert_equal ["late_explicit"], response.parsed_body["active"]
      end
    end
  end
end
