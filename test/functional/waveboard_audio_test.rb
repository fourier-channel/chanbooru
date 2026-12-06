# frozen_string_literal: true

require "test_helper"

# Fork: Waveboard sound clips on the booru (slice 4, deploy A). An Ogg Opus or
# Vorbis clip uploads like any file; its picture is its waveform; its post
# carries the sound tag and not the animated one; every page that draws a
# post draws it as the waveform with a player.
class WaveboardAudioTest < ActionDispatch::IntegrationTest
  include UploadTestHelper

  context "Uploading a sound clip" do
    setup do
      @user = create(:user)
    end

    should "make an ogg media asset whose picture is its waveform" do
      upload = assert_successful_upload("test/files/ogg/opus-mono-2s.ogg", user: @user)
      asset = upload.media_assets.first

      assert_equal("ogg", asset.file_ext)
      assert_equal(MediaFile::Audio::WAVEFORM_SIZE, [asset.image_width, asset.image_height])
      assert_in_delta(2.0, asset.duration, 0.05)
      assert_equal(true, asset.is_audio?)
      assert_equal(false, asset.is_animated?, "a sound clip is not an animation; fix: MediaAsset#is_animated?")
      assert_equal(%i[180x180 360x360 720x720 original], asset.variant_types)
    end

    should "ask no tagger about it: the waveform says nothing a tag could" do
      AutotaggerClient.any_instance.expects(:evaluate!).never
      upload = assert_successful_upload("test/files/ogg/opus-mono-2s.ogg", user: @user)
      asset = upload.media_assets.first

      assert_empty(asset.ai_tags, "a sound clip's waveform was sent to the autotagger; fix: MediaAsset.upload! skips ai_tags for audio")
      assert_empty(asset.generate_ai_tags, "regenerating asked the autotagger about a waveform; fix: MediaAsset#generate_ai_tags skips audio")
    end

    should "refuse an Ogg file holding video" do
      create_upload!("test/files/ogg/theora-video.ogg", user: @user)
      assert_match("File type is not supported", Upload.last.error)
    end

    should "refuse a clip ffmpeg cannot read to its end" do
      create_upload!("test/files/ogg/opus-truncated.ogg", user: @user)
      assert_equal("error", Upload.last.status)
      assert_match(/not supported|corrupt/, Upload.last.error)
    end

    should "refuse an Ogg file holding a codec other than Opus or Vorbis" do
      create_upload!("test/files/ogg/flac.ogg", user: @user)
      assert_match("File type is not supported", Upload.last.error)
    end
  end

  context "A sound clip's post" do
    setup do
      @user = create(:user)
      @post = create(:post_with_file, filename: "ogg/opus-mono-2s.ogg", uploader: @user).reload
    end

    should "be tagged sound and not animated" do
      as(@user) { @post.update!(tag_string: "tagme") }

      assert_equal("sound tagme", @post.reload.tag_string)
    end

    should "draw the waveform and a player on the post page" do
      get post_path(@post)

      assert_response :success
      assert_select ".image-container audio[preload=none][controls][src=?]", @post.media_asset.variant(:original).file_url
      assert_select ".image-container img[src=?]", @post.media_asset.variant(:"720x720").file_url
    end

    should "be offered to the Modulation post view as a clip with its waveform" do
      media = PostSurface.new(post: @post, viewer: @user, query: nil).send(:media_payload)

      assert_equal("audio", media[:kind])
      assert_equal(@post.file_url, media[:src])
      assert_equal(@post.media_asset.variant(:"720x720").file_url, media[:poster])
      assert_equal(MediaFile::Audio::WAVEFORM_SIZE, media[:box])
    end

    should "stay out of IQDB, where every waveform would match every other" do
      client = IqdbClient.new
      client.stubs(:enabled?).returns(true)
      client.expects(:add).never

      client.add_post(@post)
    end

    should "offer nothing to play to a viewer who may not see it" do
      Post.any_instance.stubs(:visible?).returns(false)
      media = PostSurface.new(post: @post, viewer: @user, query: nil).send(:media_payload)

      assert_nil(media[:src])
      assert_nil(media[:poster])
    end
  end
end
