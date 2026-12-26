require "test_helper"

# Safe mode withholds a questionable or explicit post from the viewers it
# covers: it is not drawn, listed or opened, as if hidden (CONTENT_GATING.md,
# section 10). The listing and the image always honoured that; these are the
# doors that open ONE post by id or md5, each of which answered the page or
# the JSON -- tags, source, commentary -- to a locked account.
#
# Inside a member's own rooms the room is the gate, so the tag read Technetium
# makes for an image in its room still answers there.
class SafeModeSinglePostDoorsTest < ActionDispatch::IntegrationTest
  setup do
    @explicit = create(:post, rating: "e")
    @general = create(:post, rating: "g")
  end

  def doors(post)
    {
      "posts#show" => [post_path(post, format: :json), 200],
      "posts#show html" => [post_path(post), 200],
      "posts#show_seq" => [show_seq_post_path(post.id, seq: "next"), 302],
      "posts#index md5" => [posts_path(md5: post.md5, format: :json), 200],
      "modulation#show" => ["/posts/#{post.id}/modulation.json", 200],
      "fourier_tag_sources#show" => ["/posts/#{post.id}/tag_sources.json", 200],
    }
  end

  def statuses(post, user)
    doors(post).to_h do |name, (path, _)|
      get_auth path, user
      [name, response.status]
    end
  end

  # A Restricted account is below full browsing, so the prev/next walk
  # refuses it whatever the post (410, ACCOUNT_LIMITS.md 2.2).
  def opened(post, seq: 302)
    doors(post).transform_values(&:last).merge("posts#show_seq" => seq)
  end

  def refused(post)
    doors(post).transform_values { 404 }
  end

  [
    ["an account not yet age-checked", -> { create(:user, age_check_pending: true) }, 302],
    ["a Restricted account", -> { create(:restricted_user, enable_safe_mode: false) }, 410],
    ["a member who turned safe mode on", -> { create(:user, enable_safe_mode: true) }, 302],
  ].each do |who, make, seq|
    should "refuse #{who} an explicit post by every single-post door" do
      assert_equal refused(@explicit), statuses(@explicit, instance_exec(&make))
    end

    should "open a general post to #{who} as before" do
      assert_equal opened(@general, seq: seq), statuses(@general, instance_exec(&make))
    end
  end

  should "refuse a post carrying a safe-mode tag the same way" do
    Danbooru.config.stubs(:safe_mode_restricted_tags).returns(["swimsuit"])
    tagged = create(:post, rating: "g", tag_string: "swimsuit")
    assert_equal refused(tagged), statuses(tagged, create(:user, age_check_pending: true))
  end

  should "open an explicit post to a member out of safe mode" do
    assert_equal opened(@explicit), statuses(@explicit, create(:user))
  end

  context "the tag read inside the reader's own rooms" do
    setup do
      Danbooru.config.stubs(:gate3_matrix_posts_enforced?).returns(true)
      @room = MatrixRoom.create!(room_id: "!in:41chan.net")
      MatrixViewerRooms.stubs(:ids).returns([MatrixViewerRooms::NOT_MATRIX, @room.id])
      @locked = create(:user, age_check_pending: true)
    end

    should "answer a locked member for an explicit Matrix post in their room" do
      @explicit.update_columns(room_ids: [@room.id]) # rubocop:disable Rails/SkipsModelValidations -- PostMxc's answer
      get_auth "/posts/#{@explicit.id}/tag_sources.json", @locked
      assert_response :success
    end

    # A link is not the post's room: the door refuses this reader the picture
    # (hidden_outside_rooms reads safe mode), so the tags are refused too.
    should "refuse a locked member an explicit non-Matrix post a bot linked into their room" do
      PostRoomLink.record!(@explicit, @room.room_id)
      assert PostRoomLink.linked_for?(@explicit, @locked), "the reader is in the linked room"
      get_auth "/posts/#{@explicit.id}/tag_sources.json", @locked
      assert_response 404
      assert_nil response.parsed_body["withheld"], "safe mode is not the room's withholding: nothing pops"
    end

    should "answer that linked post to a member of the room out of safe mode" do
      PostRoomLink.record!(@explicit, @room.room_id)
      get_auth "/posts/#{@explicit.id}/tag_sources.json", create(:user)
      assert_response :success
    end

    should "refuse a locked member an explicit post linked only into a room they are not in" do
      PostRoomLink.record!(@explicit, "!elsewhere:41chan.net")
      get_auth "/posts/#{@explicit.id}/tag_sources.json", @locked
      assert_response 404
      assert_nil response.parsed_body["withheld"], "safe mode is not the room's withholding: nothing pops"
    end

    should "still refuse the booru's own post page for that in-room post" do
      @explicit.update_columns(room_ids: [@room.id]) # rubocop:disable Rails/SkipsModelValidations -- PostMxc's answer
      get_auth post_path(@explicit, format: :json), @locked
      assert_response 404
    end
  end
end
