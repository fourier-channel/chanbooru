# frozen_string_literal: true

# Fork: a sound clip (MediaFile::Audio), drawn as its waveform with a player
# under it. The player fetches nothing until play is pressed
# (preload="none"), the same as Technetium's timeline.
class AudioComponent < ApplicationComponent
  attr_reader :media_asset, :html_options

  # @param media_asset [MediaAsset] The sound clip.
  # @param html [Hash] HTML options for the <div class="audio-component"> element.
  def initialize(media_asset, html: {})
    super
    @media_asset = media_asset
    @html_options = html
  end

  def waveform
    media_asset.variant(:"720x720")
  end
end
