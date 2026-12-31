# frozen_string_literal: true

require "test_helper"

# FFmpeg#playback_info reads the ebur128 filter's summary (loudness, range,
# true peak) from ffmpeg's log. The filter prints it from its own thread, while
# the muxer thread prints the output header ("Output #0, ..." and its stream
# lines); on a short file the two finish together and their order varies run
# to run (measured on test-audio-vorbis.mp4, 2026-12-07: 501 of 600 runs
# printed the header first, 99 the summary first). A header line can land
# inside the summary. The summary is read by its own lines wherever they fall,
# not as a fixed run of lines after "Summary:", which lost the true peak, its
# last line, in two deploy gates (2026-12-06 and 2026-12-07,
# MediaFileMp4Test "an MP4 with a Vorbis audio track").
class FFmpegLoudnessSummaryTest < ActiveSupport::TestCase
  FILE = "test/files/mp4/test-audio-vorbis.mp4"

  # The log ffmpeg writes for the file, with `foreign` inserted after the
  # summary line matching `after`, as a thread printing beside it would.
  def log_with(foreign, after:)
    output = ExternalCommand.run("ffmpeg -hide_banner #{FFmpeg.input_args(FILE, FFmpeg.demuxers(:mp4))} -af silencedetect=noise=0.0001:duration=0.25s,ebur128=metadata=1:dualmono=true:peak=true -f null /dev/null").first
    lines = output.split(/\r\n|\r|\n/)
    at = lines.index { |line| line.match?(after) }
    assert(at, "fixture: the summary has a line matching #{after.inspect}")
    (lines[..at] + foreign + lines[(at + 1)..]).join("\n")
  end

  # FFmpeg#playback_info with shell! answering `output`, and the progress file
  # written as ffmpeg writes it.
  def playback_info_from(output)
    FFmpeg.stubs(:shell!).with do |command|
      File.write(command[/-progress (\S+)/, 1], "frame=10\nout_time_ms=1000000\nprogress=end\n")
      true
    end.returns(output)
    FFmpeg.new(MediaFile.open(FILE)).playback_info
  end

  # The log with `text` joined to the summary line matching `line`, at its end
  # or at its start, with no line break between.
  def joined(text, line:, at:)
    log_lines = log_with([], after: line).split("\n").map do |log_line|
      next log_line unless log_line.match?(line)

      (at == :end) ? "#{log_line}#{text}" : "#{text}#{log_line}"
    end
    log_lines.join("\n")
  end

  # The tests below compare a summary with something spliced into it against the
  # clean one, and both answers come from the same reader, so a mistake that
  # reads both the same way agrees with itself. These pin the values ffmpeg
  # prints for each file as literals.
  context "the values read from a clean summary" do
    should "be every value ffmpeg prints, the range's Threshold over the integrated one" do
      # ffmpeg prints "Threshold: -44.6 LUFS" under Integrated loudness, then
      # "Threshold: 0.0 LUFS" under Loudness range; the second is the one kept.
      expected = { "I" => -34.7, "Threshold" => 0.0, "LRA" => 0.0, "LRA_low" => 0.0, "LRA_high" => 0.0, "Peak" => -17.6 }
      assert_equal(expected, FFmpeg.new(MediaFile.open(FILE)).playback_info[:ebur128].to_h, "fix: FFmpeg#playback_info reads all six values, and the last Threshold printed")
    end

    should "read a silent track's true peak of -inf dBFS as -1000.0" do
      # ffmpeg prints "Peak: -inf dBFS" for this file's silent AAC track.
      expected = { "I" => -70.0, "Threshold" => 0.0, "LRA" => 0.0, "LRA_low" => 0.0, "LRA_high" => 0.0, "Peak" => -1000.0 }
      assert_equal(expected, FFmpeg.new(MediaFile.open("test/files/mp4/test-silent-audio.mp4")).playback_info[:ebur128].to_h, "fix: FFmpeg#playback_info reads -inf dBFS as -1000.0")
    end
  end

  should "read the true peak when the output header lands inside the summary" do
    clean = FFmpeg.new(MediaFile.open(FILE)).playback_info[:ebur128]
    assert_equal(-17.6, clean[:Peak], "fixture: the file's true peak")

    header = ["Output #0, null, to '/dev/null':", "  Metadata:", "    major_brand     : isom", "  Stream #0:1(und): Audio: pcm_s16le, 48000 Hz, stereo, s16, 1536 kb/s (default)"]
    interleaved = playback_info_from(log_with(header, after: /^ +LRA high:/))[:ebur128]

    assert_equal(clean, interleaved, "fix: FFmpeg#playback_info reads the summary's own lines, not a fixed run of lines after Summary:")
  end

  should "read the summary when its first line lands on a part-printed line of the output header" do
    clean = FFmpeg.new(MediaFile.open(FILE)).playback_info[:ebur128]
    assert_equal(-17.6, clean[:Peak], "fixture: the file's true peak")

    # ffmpeg's log keeps one "at the start of a line" flag for every thread. The
    # header prints a stream line in pieces ("  Stream #0:1", "(und)", ": Audio: ...");
    # a summary logged between two pieces gets no "[Parsed_ebur128_1 @ 0x...]"
    # prefix and is joined to the piece before it.
    output = log_with([], after: /Parsed_ebur128.*Summary:/).sub(/^\[Parsed_ebur128_\d+ @ 0x\h+\] Summary:$/, "  Stream #0:1(und)Summary:")
    assert_no_match(/Parsed_ebur128.*Summary:/, output, "fixture: the summary line has lost its prefix")

    assert_equal(clean, playback_info_from(output)[:ebur128], "fix: FFmpeg#playback_info finds the summary by its own line, Summary:, with or without the filter's prefix")
  end

  # The same start-of-line flag joins header text to a summary line itself, with
  # no line break between them. Seen in 11 of 3000 runs on vesper (2026-12-31):
  # after "LRA high" 6 times, after "Peak" 5 times. Nothing keeps it from
  # landing in front of a value, so each value is found by its name and unit
  # anywhere in its line, never by where the line starts or ends.
  context "a summary line with output header text joined to it" do
    setup do
      @clean = FFmpeg.new(MediaFile.open(FILE)).playback_info[:ebur128]
      assert_equal(-17.6, @clean[:Peak], "fixture: the file's true peak")
    end

    should "read every value when the output header is joined after LRA high" do
      output = joined("Output #0, null, to '/dev/null':", line: /^ +LRA high:/, at: :end)
      assert_match(/LUFSOutput #0/, output, "fixture: the header is joined to the LRA high line")
      assert_equal(@clean, playback_info_from(output)[:ebur128], "fix: FFmpeg#playback_info finds LRA high by its name and unit, not by the end of its line")
    end

    should "read every value when a stream line is joined after Peak" do
      output = joined("  Stream #0:0(und): Video: wrapped_avframe, yuv420p(progressive), 1280x720, q=2-31, 200 kb/s", line: /^ +Peak:/, at: :end)
      assert_match(/dBFS  Stream #0:0/, output, "fixture: the stream line is joined to the Peak line")
      assert_equal(@clean, playback_info_from(output)[:ebur128], "fix: FFmpeg#playback_info finds Peak by its name and unit, not by the end of its line")
    end

    should "read every value when header text is joined in front of Peak" do
      output = joined("      encoder         : Lavc63.1.102 wrapped_avframe", line: /^ +Peak:/, at: :start)
      assert_match(/wrapped_avframe +Peak:/, output, "fixture: the header text is joined in front of the Peak line")
      assert_equal(@clean, playback_info_from(output)[:ebur128], "fix: FFmpeg#playback_info finds Peak by its name and unit, not by the start of its line")
    end
  end
end
