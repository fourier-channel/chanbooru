require "test_helper"
require "open3"

# The serving box runs on Europe/Berlin time, and chanbooru-deploy printed its
# start and finish times in it, with no zone. They were read and reported as
# UTC twice (coordinator #1127, #1213): an hour off, so other desks matched
# their failures against the wrong window.
#
# Proven here: every clock time the deploy prints is UTC and says so with a Z,
# whatever zone the box runs in.
class ChanbooruDeployClockTest < ActiveSupport::TestCase
  DEPLOY = Rails.root.join("bin/chanbooru-deploy").to_s
  # Berlin's rule as a POSIX TZ string: the test image has no zoneinfo, and a
  # zone name it cannot find silently means UTC, which would prove nothing.
  BERLIN = "CET-1CEST,M3.5.0,M10.5.0/3"

  # Run the deploy's own human_clock under a zone, never the whole script.
  def human_clock(tz, from, to)
    source = File.read(DEPLOY)[/^human_clock\(\) \{\n.*?^\}\n/m]
    assert source, "bin/chanbooru-deploy has no human_clock function"
    out, err, st = Open3.capture3({ "TZ" => tz }, "bash", "-c", "#{source}\nhuman_clock \"$1\" \"$2\"", "bash", from.to_s, to.to_s)
    assert_equal 0, st.exitstatus, err
    out.chomp
  end

  should "run its clock in a zone that is not UTC (the control)" do
    out, _err, _st = Open3.capture3({ "TZ" => BERLIN }, "date", "-d", "@0", "+%H")
    assert_equal "01", out.chomp
  end

  should "print UTC with a Z on a box that runs on Berlin time" do
    assert_equal "01:00:00Z", human_clock(BERLIN, 0, 3600)
  end

  should "decide whether the run crossed midnight by the UTC date, not the box's" do
    # 23:00Z on Jan 1 is already Jan 2 in Berlin; in UTC it is the same day.
    assert_equal "23:00:00Z", human_clock(BERLIN, 0, 82_800)
    assert_equal "Jan 2 01:00:00Z", human_clock(BERLIN, 0, 90_000)
  end

  should "format no clock time in the box's own zone anywhere in the script" do
    zoneless = File.readlines(DEPLOY).each_with_index.filter_map do |line, i|
      next if line.lstrip.start_with?("#")
      next unless line =~ /\bdate\b[^|;]*\+%/
      next if line =~ /\+%s\b/
      next if line =~ /\bdate -u\b|\bdate\b[^|;]* -u\b|TZ=UTC/

      "#{i + 1}: #{line.strip}"
    end
    assert_empty zoneless, "these lines print a time in the box's zone; use date -u and end the format with Z"
  end
end
