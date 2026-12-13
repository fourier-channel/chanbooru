require "test_helper"
require "open3"

# A deploy gate stamp is valid only when it came from where the gate was
# expected to run (Developer, 2026-12-13, coordinator #1622). The expected
# runner is the `runner:` that coherence.gate.yaml declares at the deployed
# commit: a hostname (vesper), or cloud:<project> for a Hetzner Cloud VM per
# run. The stamp record's line 3 says where the suite ran (fourier-coherence
# gate.py _stamp_record): the hostname, or cloud:<project>/<server id>. The
# server id changes every run, so it is never matched.
#
# Proven here: bin/chanbooru-deploy's own functions, run alone.
class ChanbooruDeployRunnerTest < ActiveSupport::TestCase
  DEPLOY = Rails.root.join("bin/chanbooru-deploy").to_s
  SHA = "15c10bc5efb68fc14ec1fd70038883c8d207b391"

  def function(name)
    source = File.read(DEPLOY)[/^#{name}\(\) \{\n.*?^\}\n/m]
    assert source, "bin/chanbooru-deploy has no #{name} function"
    source
  end

  # The record as coherence writes it, with `runner` on line 3.
  def record(runner_line)
    "deploy gate PASS\ncommit: #{SHA}\n#{runner_line}\n\ndeploy gate: bash script/fork-tests.sh\nhost: vesper\n"
  end

  def check(declared, runner_line)
    out, err, st = Open3.capture3("bash", "-c", "#{function("stamp_runner_check")}\nstamp_runner_check \"$1\" \"$2\"",
                                  "bash", record(runner_line), declared)
    assert_empty err
    [st.exitstatus, out]
  end

  def declared(yaml)
    Dir.mktmpdir do |dir|
      File.write("#{dir}/gate.yaml", yaml)
      out, err, st = Open3.capture3("bash", "-c", "#{function("declared_runner")}\ndeclared_runner \"$1\"", "bash", "#{dir}/gate.yaml")
      assert_equal 0, st.exitstatus, err
      out.chomp
    end
  end

  context "A stamp's runner" do
    should "be accepted when it is the declared host" do
      assert_equal [0, ""], check("vesper", "runner: vesper")
    end

    should "be accepted from any server of the declared cloud project" do
      assert_equal [0, ""], check("cloud:gate-runner", "runner: cloud:gate-runner/58200417")
      assert_equal [0, ""], check("cloud:gate-runner", "runner: cloud:gate-runner/1")
    end

    should "be refused from another host, naming both and the fix" do
      status, out = check("vesper", "runner: devwin")
      assert_equal 1, status
      assert_match(/ran on devwin/, out)
      assert_match(/declares runner: vesper/, out)
      assert_match(/fix:/, out)
    end

    should "be refused from the cloud when a host is declared, and from a host when the cloud is" do
      assert_equal 1, check("vesper", "runner: cloud:gate-runner/58200417").first
      assert_equal 1, check("cloud:gate-runner", "runner: vesper").first
    end

    should "be refused from another cloud project, or one that only starts with the declared name" do
      assert_equal 1, check("cloud:gate-runner", "runner: cloud:other/58200417").first
      assert_equal 1, check("cloud:gate-runner", "runner: cloud:gate-runner-2/58200417").first
    end

    should "be refused when the cloud runner names no server, or a path" do
      assert_equal 1, check("cloud:gate-runner", "runner: cloud:gate-runner").first
      assert_equal 1, check("cloud:gate-runner", "runner: cloud:gate-runner/").first
      assert_equal 1, check("cloud:gate-runner", "runner: cloud:gate-runner/1/2").first
      # Hetzner server ids are numbers.
      assert_equal 1, check("cloud:gate-runner", "runner: cloud:gate-runner/abc").first
    end

    should "be refused when the stamp has no runner line, saying it predates the check" do
      status, out = check("vesper", "")
      assert_equal 1, status
      assert_match(/names no runner/, out)
      assert_match(/fix:/, out)
    end

    should "be refused when the commit declares no runner, naming the fix" do
      status, out = check("", "runner: vesper")
      assert_equal 1, status
      assert_match(/declares no runner/, out)
      assert_match(/fix:/, out)
    end
  end

  context "The declared runner" do
    should "be read from a top-level runner: key, plain, quoted or with a comment" do
      assert_equal "vesper", declared("gate: x\nrunner: vesper\n")
      assert_equal "cloud:gate-runner", declared("runner: \"cloud:gate-runner\"\n")
      assert_equal "cloud:gate-runner", declared("runner: 'cloud:gate-runner'  # the VM\n")
    end

    should "be empty when no top-level runner: key is set, whatever the comments and other keys say" do
      assert_equal "", declared("#   runner          optional: where class B runs\nrunner_type: ccx33\n  runner: nested\n")
    end

    should "be vesper in this repo's own coherence.gate.yaml" do
      assert_equal "vesper", declared(Rails.root.join("coherence.gate.yaml").read)
    end
  end

  should "be checked by the deploy gate step, against the deployed commit's coherence.gate.yaml" do
    script = File.read(DEPLOY)
    assert_match(/declared_runner <\(git show "\$HEAD_SHA:coherence.gate.yaml"\)/, script)
    assert_match(/stamp_runner_check "\$RECORD" "\$DECLARED"/, script)
  end
end
