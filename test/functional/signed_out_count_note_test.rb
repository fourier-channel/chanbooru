# frozen_string_literal: true

require "test_helper"

# THE COUNT A SIGNED-OUT VISITOR SEES IS NOT THEIRS (operator, 2026-12-06).
# A post count is the search's or the tag's own, not what the viewer may see
# (PostQuery#estimated_count, ruled 2026-10-17), and a signed-out visitor sees
# rating g only: on production /posts?tags=4chan_cricket printed "259 posts in
# this search" over 17 tiles. The count stays; where a signed-out visitor sees
# it, a note says signed-in viewers are not limited the same way
# (MembersOnly.count_note).
class SignedOutCountNoteTest < ActionDispatch::IntegrationTest
  setup do
    Danbooru.config.stubs(:anonymous_default_deny?).returns(true)
    LandingCategory.create!(key: "featured", label: "Featured Creators", enabled: true, position: 0,
                            kind: "tags", tags: ["featured_maker"], ordering: "new", fresh_only: false)
    @uploader = create(:user)
    as(@uploader) do
      create(:artist, name: "featured_maker")
      create(:post, tag_string: "featured_maker", rating: "g")
    end
  end

  context "the Modulation pager" do
    should "note beside a signed-out visitor's count that signed-in viewers are not limited" do
      get posts_path(tags: "featured_maker", preset: "modulation")

      assert_response :success
      assert_select ".modgal-page-cur .modgal-page-count", 1
      assert_select ".modgal-page-cur .modgal-count-note", text: MembersOnly::SIGNED_OUT_COUNT_NOTE
    end

    should "draw no note for a signed-in viewer" do
      get_auth posts_path(tags: "featured_maker", preset: "modulation"), create(:user)

      assert_response :success
      assert_select ".modgal-page-cur .modgal-page-count", 1
      assert_select ".modgal-count-note", 0
    end
  end

  context "the classic header" do
    should "note beside a signed-out visitor's count that signed-in viewers are not limited" do
      get posts_path(tags: "featured_maker", preset: "historical")

      assert_response :success
      assert_select "#excerpt .post-count", 1
      assert_select "#excerpt .post-count-note", text: MembersOnly::SIGNED_OUT_COUNT_NOTE
    end

    should "draw no note for a signed-in viewer" do
      get_auth posts_path(tags: "featured_maker", preset: "historical"), create(:user)

      assert_response :success
      assert_select "#excerpt .post-count", 1
      assert_select ".post-count-note", 0
    end
  end
end
