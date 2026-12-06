# frozen_string_literal: true

require "test_helper"

# Fork: sound clips. Technetium posts a Waveboard sound clip as Ogg Opus
# (technetium src/waveboard/clipPost.ts). The booru takes an Ogg file holding
# exactly one Opus or Vorbis stream and nothing else; its picture is its
# waveform, drawn by ffmpeg, so its width and height are the waveform's and
# every preview is cut from it. The fixtures in test/files/ogg were made with
# ffmpeg from generated tones, so no outside file is involved.
class MediaFileOggTest < ActiveSupport::TestCase
  context "Previews" do
    should "be generated properly" do
      should_generate_previews(
        "ogg",
        # FLAC: the build has no FLAC decoder, and the file is refused anyway.
        failures: %w[test/files/ogg/theora-video.ogg test/files/ogg/opus-truncated.ogg test/files/ogg/flac.ogg],
      )
    end
  end

  context "an Opus clip" do
    should "be parsed correctly" do
      file = MediaFile.open("test/files/ogg/opus-mono-2s.ogg")

      assert_instance_of(MediaFile::Audio, file)
      assert_equal(:ogg, file.file_ext)
      assert_equal("audio/ogg", file.mime_type.to_s)
      assert_equal(MediaFile::Audio::WAVEFORM_SIZE, file.dimensions)
      assert_equal(true, file.is_audio?)
      assert_equal(false, file.is_video?)
      assert_equal(false, file.is_image?)
      assert_equal(false, file.is_animated?, "a sound clip is not an animation; fix: MediaFile::Audio#is_animated?")
      assert_equal(true, file.has_audio?)
      assert_equal(true, file.is_supported?)
      assert_equal(false, file.is_corrupt?)
      assert_in_delta(2.0, file.duration, 0.05)
      assert_equal("opus", file.metadata["FFmpeg:AudioCodec"])
      assert_operator(file.metadata["FFmpeg:AudioPeakLoudness"].to_f, :>, 0.0003, "the tone is audible, so the post gets the sound tag (ExifTool::Metadata#has_sound?)")
    end

    should "draw its waveform: a preview that is not blank" do
      file = MediaFile.open("test/files/ogg/opus-mono-2s.ogg")
      preview = file.preview!(720, 720, format: :jpeg, quality: 85)

      assert_equal(MediaFile::Audio::WAVEFORM_SIZE, preview.dimensions)
      assert_operator(Vips::Image.new_from_file(preview.path).min, :<, 200, "the waveform preview is blank; fix: FFmpeg#waveform! draws with showwavespic")
    end
  end

  context "a Vorbis clip" do
    should "be supported" do
      file = MediaFile.open("test/files/ogg/vorbis-stereo-2s.ogg")

      assert_instance_of(MediaFile::Audio, file)
      assert_equal(true, file.is_supported?)
      assert_equal("vorbis", file.metadata["FFmpeg:AudioCodec"])
      assert_in_delta(2.0, file.duration, 0.05)
    end
  end

  context "an Ogg file that is not one Opus or Vorbis stream" do
    should "not be supported: a Theora video" do
      assert_equal(false, MediaFile.open("test/files/ogg/theora-video.ogg").is_supported?)
    end

    should "not be supported: FLAC" do
      assert_equal(false, MediaFile.open("test/files/ogg/flac.ogg").is_supported?)
    end

    should "not be supported: two sound streams" do
      assert_equal(false, MediaFile.open("test/files/ogg/two-opus-streams.ogg").is_supported?)
    end
  end

  context "FileTypeDetector" do
    should "detect an Ogg file by its OggS capture pattern" do
      File.open("test/files/ogg/opus-mono-2s.ogg", binmode: true) do |file|
        assert_equal(:ogg, FileTypeDetector.new(file).file_ext)
        assert_equal("audio/ogg", FileTypeDetector.new(file).mime_type)
      end
    end
  end
end
