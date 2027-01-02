# frozen_string_literal: true

require "test_helper"

# A POST'S PICTURE THROUGH A LIVE COPY (#4888 part 5). A Matrix post's image
# is linked at its own mxc:// source. When every copy at that source is gone
# (fourier-auth answered it with no room), the post still has a picture if
# the same bytes were posted again elsewhere (a post_mxcs alias) and that
# upload is live in a room the viewer is in: the booru links that upload.
# Otherwise the link stays the source's, which the door refuses, as before.
class PostMxcServedTest < ActiveSupport::TestCase
  ORIGIN = "https://chat.example"

  def md5 = SecureRandom.hex(16)

  def room(name) = MatrixRoom.intern!([name]).fetch(name)

  def answer!(mxc, rooms:, site_asset: false)
    MatrixMedia.create!(mxc: mxc, uploader: "@up:41chan.net", site_asset: site_asset, room_ids: rooms.map { |name| room(name) }.sort,
                        snapshot_head: 100, snapshot_at: Time.zone.now)
  end

  # The viewer's room set, as MatrixViewerRooms answers it for a signed-in
  # Matrix viewer: 0, -1 and their rooms.
  def viewer_in(*names)
    MatrixViewerRooms.stubs(:ids).returns([MatrixViewerRooms::NOT_MATRIX, MatrixViewerRooms::SITE_ASSET, *names.map { |name| room(name) }].sort)
    create(:user, matrix_id: "@viewer:41chan.net")
  end

  def matrix_post(source = "mxc://41chan.net/source#{SecureRandom.hex(4)}")
    asset = create(:media_asset, md5: md5, file_ext: "jpg")
    as(create(:builder_user)) { create(:post, md5: asset.md5, media_asset: asset, source: source) }
  end

  def alias!(post, mxc)
    assert_equal :accepted, PostMxc.record_alias!(post, mxc)
  end

  setup do
    @post = matrix_post
    @source = @post.source
    @copy = "mxc://41chan.net/copy#{SecureRandom.hex(4)}"
  end

  should "link the post's own source while it is live, even when a live copy shares the viewer's room" do
    answer!(@source, rooms: ["!a:41chan.net"])
    answer!(@copy, rooms: ["!b:41chan.net"])
    alias!(@post, @copy)
    assert_equal @source, PostMxc.served_mxc(@post, viewer_in("!b:41chan.net"))
  end

  should "link the post's own source while fourier-auth has not answered for it" do
    answer!(@copy, rooms: ["!b:41chan.net"])
    alias!(@post, @copy)
    assert_equal @source, PostMxc.served_mxc(@post, viewer_in("!b:41chan.net"))
  end

  should "link a live copy in a room the viewer is in once the source is deleted" do
    answer!(@source, rooms: [])
    answer!(@copy, rooms: ["!b:41chan.net"])
    alias!(@post, @copy)
    assert_equal @copy, PostMxc.served_mxc(@post, viewer_in("!b:41chan.net"))
  end

  should "link a live copy that is a site asset for a signed-in Matrix viewer" do
    answer!(@source, rooms: [])
    answer!(@copy, rooms: [], site_asset: true)
    alias!(@post, @copy)
    assert_equal @copy, PostMxc.served_mxc(@post, viewer_in)
  end

  should "keep the deleted source when the live copy is in a room the viewer is not in" do
    answer!(@source, rooms: [])
    answer!(@copy, rooms: ["!b:41chan.net"])
    alias!(@post, @copy)
    assert_equal @source, PostMxc.served_mxc(@post, viewer_in("!a:41chan.net"))
  end

  should "keep the deleted source when no upload of it is live" do
    dead = "mxc://41chan.net/dead#{SecureRandom.hex(4)}"
    answer!(@source, rooms: [])
    answer!(dead, rooms: [])
    alias!(@post, dead)
    answer!(@copy, rooms: ["!b:41chan.net"]) # a live image of another post's
    PostMxc.create!(post: matrix_post, mxc: @copy, source: PostMxc::ALIAS)
    assert_equal @source, PostMxc.served_mxc(@post, viewer_in("!b:41chan.net"))
  end

  should "keep the deleted source for a signed-out viewer" do
    answer!(@source, rooms: [])
    answer!(@copy, rooms: ["!b:41chan.net"], site_asset: true)
    alias!(@post, @copy)
    assert_equal [MatrixViewerRooms::NOT_MATRIX], MatrixViewerRooms.ids(User.anonymous)
    assert_equal @source, PostMxc.served_mxc(@post, User.anonymous)
  end

  should "ask for the rooms of the viewer it is given, not of the current user" do
    answer!(@source, rooms: [])
    answer!(@copy, rooms: ["!b:41chan.net"])
    alias!(@post, @copy)
    viewer = create(:user, matrix_id: "@viewer:41chan.net")
    MatrixViewerRooms.stubs(:ids).returns([MatrixViewerRooms::NOT_MATRIX])
    MatrixViewerRooms.stubs(:ids).with(viewer).returns([MatrixViewerRooms::NOT_MATRIX, MatrixViewerRooms::SITE_ASSET, room("!b:41chan.net")].sort)
    as(create(:user, matrix_id: "@other:41chan.net")) do
      assert_equal @copy, PostMxc.served_mxc(@post, viewer)
      assert_equal @source, PostMxc.served_mxc(@post)
    end
  end

  should "keep a source that is a live site asset in no room, though a live copy shares the viewer's room" do
    answer!(@source, rooms: [], site_asset: true)
    answer!(@copy, rooms: ["!b:41chan.net"])
    alias!(@post, @copy)
    assert_equal @source, PostMxc.served_mxc(@post, viewer_in("!b:41chan.net"))
  end

  should "answer nil for a post that is not a Matrix post" do
    post = as(create(:builder_user)) { create(:post, md5: md5, source: "https://example.com/a.png") }
    assert_nil PostMxc.served_mxc(post, viewer_in("!b:41chan.net"))
  end

  should "keep the copy's rooms on the post when the source is deleted, and drop them when the copy is too (tunnel, #4887)" do
    payload = lambda do |head, mxcs|
      { "stream" => "live", "from" => 0, "to" => head, "snapshot" => { "head" => head, "at" => 1_792_026_850_598 + head },
        "mxcs" => mxcs.map { |mxc, rooms| { "mxc" => mxc, "uploader" => "@up:41chan.net", "site_asset" => false, "rooms" => rooms, "newest_ordering" => 5 } }}
    end
    alias!(@post, @copy)
    MatrixPlacements.apply!(payload.call(10, [[@source, ["!a:41chan.net"]], [@copy, ["!b:41chan.net"]]]))
    assert_equal [room("!a:41chan.net"), room("!b:41chan.net")].sort, @post.reload.room_ids

    MatrixPlacements.apply!(payload.call(20, [[@source, []]]))
    assert_equal [room("!b:41chan.net")], @post.reload.room_ids

    MatrixPlacements.apply!(payload.call(30, [[@copy, []]]))
    assert_equal [], @post.reload.room_ids
  end

  context "the media door, deployed" do
    setup do
      Rails.env.stubs(:local?).returns(false)
      Danbooru.config.stubs(:fourier_media_origin).returns(ORIGIN)
      Danbooru.config.stubs(:fourier_gate_path).returns("/gate")
      answer!(@source, rooms: [])
      answer!(@copy, rooms: ["!b:41chan.net"])
      alias!(@post, @copy)
    end

    should "send the picture, its thumbnail and every size to the live copy for a viewer in its room" do
      CurrentUser.scoped(viewer_in("!b:41chan.net")) do
        id = @copy.delete_prefix("mxc://41chan.net/")
        assert_equal "#{ORIGIN}/_matrix/client/v1/media/download/41chan.net/#{id}", Danbooru.config.media_asset_file_url(@post.media_asset.variant(:original), "")
        %w[180x180 360x360 720x720].each do |size|
          width = size.split("x").first
          assert_equal "#{ORIGIN}/_matrix/client/v1/media/thumbnail/41chan.net/#{id}?width=#{width}&height=#{width}&method=scale", Danbooru.config.media_asset_file_url(@post.media_asset.variant(size), "")
        end
        assert_equal "#{ORIGIN}/_matrix/client/v1/media/thumbnail/41chan.net/#{id}?width=850&height=850&method=scale", Danbooru.config.media_asset_file_url(@post.media_asset.variant(:sample), "")
      end
    end

    should "send a viewer outside the copy's rooms to the deleted source, as before" do
      CurrentUser.scoped(viewer_in("!a:41chan.net")) do
        id = @source.delete_prefix("mxc://41chan.net/")
        assert_equal "#{ORIGIN}/_matrix/client/v1/media/download/41chan.net/#{id}", Danbooru.config.media_asset_file_url(@post.media_asset.variant(:original), "")
      end
    end
  end
end
