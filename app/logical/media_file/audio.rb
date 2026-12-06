# frozen_string_literal: true

# Fork: a MediaFile for a sound clip, an Ogg file holding exactly one Opus or
# Vorbis stream. Technetium posts Waveboard sound clips this way
# (technetium src/waveboard/clipPost.ts).
#
# A sound clip has no picture of its own, so its picture is its waveform, drawn
# by ffmpeg at WAVEFORM_SIZE. That size is the file's width and height (a media
# asset's are NOT NULL, and every surface that lays a post out by its aspect
# ratio then draws a wide strip), and every preview is cut from it.
class MediaFile::Audio < MediaFile
  # The waveform's width and height: three to one, at the largest preview's width.
  WAVEFORM_SIZE = [FFmpeg::PREVIEW_SIZE, FFmpeg::PREVIEW_SIZE / 3].freeze

  # The codecs a browser's <audio> plays from an Ogg file.
  CODECS = %w[opus vorbis].freeze

  delegate :duration, :has_audio?, :is_corrupt?, :error, :packet_count, :audio_codec, :audio_stream, :audio_streams,
           :video_streams, :audio_bit_rate, :silence_percentage, :average_loudness, :peak_loudness, :loudness_range, to: :ffmpeg

  def close
    super
    @waveform&.close
  end

  def dimensions
    WAVEFORM_SIZE
  end

  def preview!(max_width, max_height, **options)
    waveform.preview!(max_width, max_height, **options)
  end

  def metadata
    super.merge({
      "FFmpeg:Error" => error,
      "FFmpeg:AudioCodec" => audio_codec,
      "FFmpeg:AudioProfile" => audio_stream[:profile],
      "FFmpeg:AudioLayout" => audio_stream[:channel_layout],
      "FFmpeg:AudioBitRate" => audio_bit_rate,
      "FFmpeg:AudioPeakLoudness" => peak_loudness,
      "FFmpeg:AudioAverageLoudness" => average_loudness,
      "FFmpeg:AudioLoudnessRange" => loudness_range,
      "FFmpeg:AudioSilencePercentage" => silence_percentage,
    }.compact_blank)
  end

  # One sound stream in a codec a browser plays, and nothing else: no video,
  # which an Ogg file may also hold (Theora).
  def is_supported?
    audio_streams.size == 1 && video_streams.empty? && audio_codec.in?(CODECS)
  end

  private

  def ffmpeg
    FFmpeg.new(self)
  end

  def waveform
    @waveform ||= ffmpeg.waveform!(*WAVEFORM_SIZE)
  end

  memoize :ffmpeg, :metadata, :duration, :has_audio?
end
