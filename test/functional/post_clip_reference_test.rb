# frozen_string_literal: true

require "test_helper"

# A Waveboard clip's reference (coordinator rulings, posts #325 and #330): the
# clip's post keeps its mxc as its source, and the reference to the work it
# was sliced from -- provider, video id, slice begin and end -- is a record of
# its own (PostClipReference), never the source. A source that is not an mxc
# would make the media gate release the file outside its rooms, so a clip
# post with one is refused before any post is made.
class PostClipReferenceTest < ActionDispatch::IntegrationTest
  MXC = "mxc://#{Danbooru.config.fourier_matrix_server_name}/clipMediaId01".freeze
  CLIP = { provider: "youtube", video_id: "dQw4w9WgXcQ", start_ms: 12_000, end_ms: 27_500 }.freeze

  setup do
    @bot = create(:user)
  end

  def create_clip_post(source:, clip: CLIP)
    upload = build(:upload, uploader: @bot, media_asset_count: 1, status: "completed")
    asset = create(:upload_media_asset, upload: upload, media_asset: build(:media_asset))
    post_auth posts_path(format: :json), @bot, params: { upload_media_asset_id: asset.id, post: { rating: "s", tag_string: "tagme", source: source, **(clip ? { clip: clip } : {}) }}
  end

  context "a clip post" do
    should "be made with its reference beside an mxc source" do
      assert_difference(["Post.count", "PostClipReference.count"], 1) { create_clip_post(source: MXC) }

      assert_response :success
      post = Post.last
      assert_equal(MXC, post.source)
      assert_equal(CLIP.stringify_keys, post.clip_reference.slice(*CLIP.keys.map(&:to_s)))
    end

    should "start closed to every room, like any new Matrix post" do
      create_clip_post(source: MXC)

      assert_equal([], Post.last.room_ids)
    end

    should "be refused with a source that is not an mxc, and make nothing" do
      ["https://www.youtube.com/watch?v=#{CLIP[:video_id]}", "", "mxc:/not/one"].each do |source|
        assert_no_difference(["Post.count", "PostClipReference.count"]) { create_clip_post(source: source) }

        assert_response 422
        assert_match(/clip post's source must be its mxc/, response.parsed_body.to_s, "source #{source.inspect}")
      end
    end

    should "be refused with a reference it cannot hold, and make nothing" do
      [
        CLIP.merge(provider: "vimeo"),
        CLIP.merge(video_id: "not an id"),
        CLIP.merge(start_ms: 27_500),
        CLIP.merge(start_ms: -1),
        CLIP.except(:end_ms),
      ].each do |clip|
        assert_no_difference(["Post.count", "PostClipReference.count"]) { create_clip_post(source: MXC, clip: clip) }

        assert_response 422, "clip #{clip.inspect}"
      end
    end

    # Checked on the model: a new clip post is closed to every room, so no
    # person reaches its edit page until its rooms are known.
    should "keep its mxc as its source: an edit to another is refused" do
      create_clip_post(source: MXC)
      post = Post.last

      assert_not(as(@bot) { post.update(source: "https://www.youtube.com/watch?v=#{CLIP[:video_id]}") })
      assert_match(/clip post's source must be its mxc/, post.errors.full_messages.join)
      assert_equal(MXC, post.reload.source)
    end
  end

  should "leave a post made without a clip as it was" do
    assert_difference("Post.count", 1) { create_clip_post(source: "https://example.com/art.png", clip: nil) }

    assert_response :success
    assert_nil(Post.last.clip_reference)
  end
end
