require "test_helper"
require "open3"

# The cloud gate runner (posts #1622, #1713) builds the test images on a
# builder VM with script/runner-build.sh, keyed on the paths the runner key
# prints, and brings the stack up on each runner with script/runner-setup.sh.
# A VM run costs minutes and money to fail, so what can be checked here is.
class ChanbooruRunnerScriptsTest < ActiveSupport::TestCase
  RUNTIME = Rails.root.join("script/chanbooru-runtime-files.sh").to_s

  def tracked?(path)
    _out, _err, st = Open3.capture3("git", "-C", Rails.root.to_s, "ls-files", "--error-unmatch", path)
    st.success?
  end

  should "key the images on paths that are all in the repository" do
    out, err, st = Open3.capture3("bash", "-c", "source #{RUNTIME} && printf '%s\\n' \"${DEV_RUNTIME_FILES[@]}\"")
    assert_equal 0, st.exitstatus, err
    paths = out.split("\n") + %w[docker/elasticmq docker/archives]
    assert_includes paths, "package-lock.json"
    assert_includes paths, "Dockerfile"
    assert_empty paths.reject { |p| tracked?(p) }, "the image key names paths git does not track"
  end

  should "name in docker-compose.dev.yaml the elasticmq and archives tags the build makes" do
    compose = Rails.root.join("docker-compose.dev.yaml").read
    %w[elasticmq archives].each do |name|
      tree, _err, st = Open3.capture3("git", "-C", Rails.root.to_s, "rev-parse", "HEAD:docker/#{name}")
      assert st.success?
      assert_includes compose.lines.map(&:chomp), "    image: chanbooru-#{name}:#{tree[0, 12]}"
    end
  end

  should "refuse to build an image named for a commit the checkout is not at" do
    out, _err, st = Open3.capture3({ "DOCKER_IMAGE_REVISION" => "0" * 40 }, "bash", Rails.root.join("script/runner-build.sh").to_s)
    assert_equal 2, st.exitstatus
    assert_match(/FAIL: DOCKER_IMAGE_REVISION is 0{40}/, out)
    assert_match(/fix:/, out)
  end

  # elasticmq and archives are promoted (bin/chanbooru-image), never built
  # where they run, so the runner loads the promoted image onto the builder
  # and the build must use it, not cold-build its Dockerfile (coordinator
  # #1823, #1825). A fake docker on PATH answers `image inspect` as told and
  # records what it was asked to build.
  def run_build_with_fake_docker(loaded:)
    Dir.mktmpdir do |dir|
      log = File.join(dir, "calls")
      File.write(File.join(dir, "docker"), <<~SH)
        #!/usr/bin/env bash
        echo "$*" >> #{log}
        if [[ "$1 $2" == "image inspect" ]]; then exit #{loaded ? 0 : 1}; fi
        if [[ "$1" == "build" ]]; then cat > /dev/null; fi
        exit 0
      SH
      File.chmod(0o755, File.join(dir, "docker"))
      out, err, st = Open3.capture3({ "PATH" => "#{dir}:#{ENV.fetch("PATH")}", "DOCKER_IMAGE_REVISION" => nil }, "bash", Rails.root.join("script/runner-build.sh").to_s, chdir: Rails.root.to_s)
      assert_equal 0, st.exitstatus, out + err
      File.readlines(log).grep(/\Abuild /).map { |call| call[/--tag (\S+)/, 1] }
    end
  end

  should "use a promoted image already loaded instead of building it" do
    assert_equal %w[danbooru:development], run_build_with_fake_docker(loaded: true)
    built = run_build_with_fake_docker(loaded: false)
    assert_equal 3, built.size, "control: with nothing loaded, all three are built"
  end

  # The builder's proxy does not allow github.com, which on https would also
  # carry git clone and push; codeload serves tarballs only (coordinator
  # #1819).
  should "fetch nothing for the image from github.com" do
    fetches = Rails.root.join("Dockerfile").readlines.grep_v(/\A\s*#/).join.scan(%r{https://[^/"\s]+})
    assert_includes fetches, "https://codeload.github.com", "control: the source archives come from codeload"
    assert_not_includes fetches, "https://github.com"
  end

  # A fresh checkout has no .env (it is gitignored), and compose used to fall
  # back to upstream's development image without a word (coordinator #1717).
  should "refuse, in compose and in the test runner, a dev image nobody named" do
    compose = Rails.root.join("docker-compose.dev.yaml").read
    uses = compose.scan(/\$\{DANBOORU_DEV_IMAGE[^}]*\}/)
    assert_operator uses.size, :>=, 2
    assert_empty uses.grep_v(/\A\$\{DANBOORU_DEV_IMAGE:\?.*runner-setup\.sh.*\}\z/), "every use must refuse an unset value and name the fix"
    assert_match(/FAIL: no dev image is named/, Rails.root.join("script/run-tests.sh").read)
  end

  # The lookup watcher runs as root with every capability dropped, so it
  # reads the gems only through world-traversable directories. Ubuntu's
  # login.defs makes a new home 0750; the buildx container builder vesper
  # uses left /home/danbooru 0755 anyway, the daemon's own builder (the cloud
  # runner's) kept 0750, and there the watcher found no gem at all
  # (coordinator #1986). Measured with both builders 2026-12-14.
  should "make the danbooru home traversable whatever builder builds the image" do
    useradd = Rails.root.join("Dockerfile").readlines.grep(/\A\s*useradd /)
    assert_equal 1, useradd.size, "control: the Dockerfile makes the user in one place"
    assert_match(/--create-home .*--key HOME_MODE=0755/, useradd.first)
  end

  # A cloud runner's watcher failed with only bundler's first line in the log
  # (coordinator #1986), and a run there costs money, so a watcher that does
  # not start prints the rest of what it said and what the image holds, read
  # the way the watcher runs: same image, same user, same mount.
  should "say why, with the image's own evidence, when the lookup watcher does not start" do
    Dir.mktmpdir do |dir|
      gems = File.join(dir, "bundle")
      FileUtils.mkdir_p([File.join(gems, "gems/rails-8.1.4.1"), File.join(gems, "specifications")])
      FileUtils.touch(File.join(gems, "specifications/rails-8.1.4.1.gemspec"))
      log = File.join(dir, "calls")
      File.write(File.join(dir, "docker"), <<~SH)
        #!/usr/bin/env bash
        echo "$*" >> #{log}
        case "$*" in
          "image inspect"*) exit 1 ;;
          compose*" ps "*) echo ctr0 ;;
          top*) echo "PID COMMAND" ;;
          *lookup-watch.rb*) echo "materialize: Could not find rails-8.1.4.1"; echo "second line of the watcher"; exit 7 ;;
          *"--entrypoint sh"*) exec env GEM_HOME=#{gems} GEM_PATH=#{gems} DOCKER_IMAGE_REVISION=feedface sh -s ;;
          *"--user 1000"*) echo "uid 1000 control answered" ;;
          *) echo "unexpected docker call: $*" >&2; exit 99 ;;
        esac
      SH
      File.chmod(0o755, File.join(dir, "docker"))
      env = { "PATH" => "#{dir}:#{ENV.fetch("PATH")}", "DANBOORU_DEV_IMAGE" => "fake:image", "CHANBOORU_TEST_LOCK" => File.join(dir, "lock") }
      out, err, st = Open3.capture3(env, "bash", Rails.root.join("script/run-tests.sh").to_s, "test/unit/none_test.rb", chdir: Rails.root.to_s)

      assert_equal 2, st.exitstatus, out + err
      assert_match(/FAIL: the lookup watcher did not start: materialize: Could not find rails-8\.1\.4\.1/, out)
      assert_match(/second line of the watcher/, out)
      assert_match(/image revision: feedface/, out)
      assert_match(/gems under GEM_HOME: 1 dirs, 1 specifications, 1 rails/, out)
      assert_match(/uid 1000 control answered/, out)
      evidence = File.readlines(log).grep(/--entrypoint sh/)
      assert_equal 1, evidence.size, "control: the evidence was read by one docker run"
      assert_match(%r{--user 0 --cap-drop ALL --cap-add NET_RAW -v #{Regexp.escape(Rails.root.to_s)}:/danbooru:ro .*fake:image}, evidence.first, "read as the watcher runs")
      assert_match(%r{#{Regexp.escape(gems)} \(uid gid mode\) \d+ \d+ \d+;}, out)
    end
  end

  # vesper's .env sets DEVBOORU_CANONICAL_URL for its dev server, and base-env
  # handed it to the test service too, so vesper ran the suite under its own
  # URL while a fresh runner ran it under upstream's default (coordinator
  # #1719). Asked of this process, so it holds for the container as it runs.
  should "run the tests under upstream's canonical URL on every box" do
    assert ENV["DANBOORU_CANONICAL_URL"].to_s.empty?, "pin DANBOORU_CANONICAL_URL empty on the test service in docker-compose.dev.yaml, then recreate it"
    gate = YAML.safe_load(Rails.root.join("coherence.gate.yaml").read, aliases: true)
    assert_includes gate["deploy_full_when"], "docker-compose.dev.yaml"
  end

  should "bring the stack up without pulling, with the dev image named" do
    setup = Rails.root.join("script/runner-setup.sh").read
    assert_match(/up --detach --pull never/, setup)
    assert_match(/DANBOORU_DEV_IMAGE=danbooru:development/, setup)
  end
end
