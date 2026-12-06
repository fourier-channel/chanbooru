# frozen_string_literal: true

require "test_helper"

# THE WAVEBOARD STOCK LIBRARY (technetium docs/design/IMMERSIVE_CONTENT_POSTING.md
# sections 3-4; coordinator ruling, post #325 point 3): a stock item is a post
# carrying the `stock` tag (WaveboardStock::TAG). It opens outside its rooms
# -- in the booru's own search, which is the library, and at the media door --
# up to the reader's rank: every other gate still applies, and redaction still
# wins. Only its vote approval lists it (Post#list_in_stock!); only staff take
# it off.
class WaveboardStockTest < ActionDispatch::IntegrationTest
  MXID = "@member:41chan.net"

  def answer(rooms)
    body = { mxid: MXID, rooms: rooms.sort, count: rooms.size, digest: "d", as_of: Time.zone.now.iso8601 }.to_json
    HTTP::Response.new(status: 200, body: body, version: "1.1", request: nil, headers: { "Content-Type" => "application/json" })
  end

  def placed!(post, rooms)
    ids = MatrixRoom.intern!(rooms)
    MatrixMedia.create!(mxc: post.source, room_ids: rooms.map { ids.fetch(it) }.sort, site_asset: false, snapshot_head: 1, snapshot_at: Time.zone.now)
    PostMxc.recompute_room_ids!([post.id])
    post.reload
  end

  def hidden?(post, user)
    CurrentUser.set(user: user, request: @request) do
      CreatorVisibility.forget!
      one = post.reload.hidden_from?(user)
      relation = Post.hidden_from(user)
      assert_equal(one, !relation.nil? && relation.exists?(id: post.id), "the per-post rule and the relation must agree")
      one
    end
  end

  def search_ids(user)
    get_auth posts_path(format: :json), user, params: { tags: "waveboard_case", limit: 100 }, headers: { "X-Fourier-Identity" => MXID }
    assert_response :success
    response.parsed_body.pluck("id")
  end

  def door(post) = MediaDoorAsk.hidden_from_reader("md5:#{post.md5}", MXID).sole

  setup do
    cookies["fourier_session"] = "session-of-member"
    Danbooru::Http.any_instance.stubs(:get).returns(answer([]))
    Danbooru.config.stubs(:gate3_matrix_posts_enforced?).returns(true)
    @member = create(:user, matrix_id: MXID)
    @uploader = create(:approver_user, name: "tunnel")
    @clip = as(@uploader) { create(:post, md5: SecureRandom.hex(16), uploader: @uploader, tag_string: "waveboard_case", source: "mxc://41chan.net/clip") }
    placed!(@clip, ["!clips:41chan.net"])
  end

  context "a stock item" do
    should "open outside its rooms once listed, in search and at the media door" do
      assert(hidden?(@clip, @member))
      assert_not_includes(search_ids(@member), @clip.id)
      assert(door(@clip)[:hidden_outside_rooms])

      @clip.list_in_stock!

      assert_not(hidden?(@clip, @member))
      assert_includes(search_ids(@member), @clip.id)
      assert_not(door(@clip)[:hidden_outside_rooms])
    end

    should "stay hidden when its every placement was redacted: redaction still wins" do
      @clip.list_in_stock!
      @clip.update_columns(room_ids: []) # rubocop:disable Rails/SkipsModelValidations -- what a redaction push leaves

      assert(hidden?(@clip, @member))
      assert(door(@clip)[:hidden_outside_rooms])
    end

    should "open only up to the reader's rank: a gated stock item stays hidden from a reader without the flag" do
      as(@uploader) { @clip.update!(tag_string: "waveboard_case child") }
      @clip.list_in_stock!

      assert(hidden?(@clip, @member))
      assert(door(@clip)[:hidden_outside_rooms])
    end
  end

  context "the stock tag" do
    should "be refused to a member and to a moderator who add it by hand" do
      [@member, create(:moderator_user)].each do |user|
        assert_not(as(user) { @clip.reload.update(tag_string: "waveboard_case stock") }, "#{user.level_string} listed it")
        assert_match(/only its vote approval adds it/, @clip.errors.full_messages.join)
      end
      assert_not(@clip.reload.has_tag?(WaveboardStock::TAG))
    end

    should "be taken off by staff, and not by a member" do
      @clip.list_in_stock!

      assert_not(as(@member) { @clip.reload.update(tag_string: "waveboard_case") })
      assert(@clip.reload.has_tag?(WaveboardStock::TAG))

      assert(as(create(:moderator_user)) { @clip.reload.update(tag_string: "waveboard_case") })
      assert_not(@clip.reload.has_tag?(WaveboardStock::TAG))
    end
  end
end
