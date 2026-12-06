# frozen_string_literal: true

require "test_helper"

# Fork: a sound clip is drawn as its waveform with a player under it. The
# player fetches nothing until play is pressed (preload="none"), the same as
# Technetium's timeline.
class AudioComponentTest < ViewComponent::TestCase
  include Rails.application.routes.url_helpers

  context "The AudioComponent" do
    should "draw the waveform and a player that fetches nothing until play" do
      asset = MediaAsset.upload!(MediaFile.open("test/files/ogg/opus-mono-2s.ogg"))
      node = render_inline(AudioComponent.new(asset))

      assert_equal(asset.variant(:"720x720").file_url, node.css(".audio-component img").attr("src").value)
      player = node.css(".audio-component audio")
      assert_equal(asset.variant(:original).file_url, player.attr("src").value)
      assert_equal("none", player.attr("preload").value, "the player fetched the clip before play; fix: AudioComponent draws preload=\"none\"")
      assert(player.attr("controls").present?)
    end
  end

  context "The MediaAssetComponent" do
    should "draw a sound clip with the AudioComponent" do
      asset = MediaAsset.upload!(MediaFile.open("test/files/ogg/opus-mono-2s.ogg"))
      node = render_inline(MediaAssetComponent.new(media_asset: asset, current_user: create(:user)))

      assert_equal(asset.variant(:original).file_url, node.css(".media-asset-component audio").attr("src").value)
    end
  end

  context "The PostPreviewComponent" do
    should "show a sound clip's length and its sound icon" do
      post = create(:post_with_file, tag_string: "sound", filename: "ogg/opus-mono-2s.ogg").reload
      node = render_inline(PostPreviewComponent.new(post: post, current_user: User.anonymous))

      assert_equal(post.media_asset.variant("180x180").file_url, node.css("article img").attr("src").value)
      assert_equal("0:02", node.css("article .post-duration").text.strip)
      assert(node.css("article .volume-high-icon").present?)
    end
  end
end
