# frozen_string_literal: true

require "test_helper"
require "open3"

# The creator-data canary's host side (bin/chanbooru-canary; coordinator
# #1785, approved #1800): the spool the booru writes alerts into, mounted
# into the containers, and the units that send them as Fourier-chan. Held
# together here: one path in the script, the compose file and the units, the
# check refusing what the install would not leave, and the deploy running
# that check before it builds anything.
class ChanbooruCanaryScriptTest < ActiveSupport::TestCase
  SCRIPT = Rails.root.join("bin/chanbooru-canary").to_s
  COMPOSE = Rails.root.join("docker-compose.yaml").to_s
  DEPLOY = Rails.root.join("bin/chanbooru-deploy").to_s
  UNITS = Rails.root.join("script/creator-canary").to_s

  # [exit status, stdout, stderr] of a function in the sourced script.
  def canary(function, *args)
    out, err, st = Open3.capture3("bash", "-c", 'source "$1"; fn=$2; shift 2; "$fn" "$@"', "bash", SCRIPT, function.to_s, *args.map(&:to_s))
    [st.exitstatus, out, err]
  end

  def script_constant(name)
    out, _err, st = Open3.capture3("bash", "-c", 'source "$1"; printf %s "${!2}"', "bash", SCRIPT, name)
    assert st.success?, "could not source #{SCRIPT}"
    out
  end

  def unit(name) = File.read(File.join(UNITS, name))

  setup do
    @dir = Dir.mktmpdir("canary-script")
    @uid = Process.uid.to_s
    @group = Etc.getgrgid(Process.gid).name
  end

  teardown do
    FileUtils.rm_rf(@dir)
  end

  should "mount the installed spool into every booru container, and never create a missing one" do
    compose = YAML.load_file(COMPOSE, aliases: true)
    spool = script_constant("SPOOL_DIR")
    %w[danbooru cron jobs].each do |service|
      mount = compose.dig("services", service, "volumes").find { |volume| volume.is_a?(Hash) && volume["target"] == "/canary-spool" }
      assert mount, "#{service} must mount the canary spool at /canary-spool"
      assert_equal(["bind", spool, false], [mount["type"], mount["source"], mount.dig("bind", "create_host_path")], service)
    end
    assert_includes(Rails.root.join("config/danbooru_default_config.rb").read, %{"/canary-spool"}, "production's creator_canary_spool is the mount's target")
  end

  should "send from the spool the script installs, as fourier-guide" do
    spool = script_constant("SPOOL_DIR")
    service = unit("fourier-creator-canary.service")

    assert_match(/^User=fourier-guide$/, service)
    assert_match(%r{^ExecStart=/usr/bin/node /srv/danbooru/current/script/creator-canary/send\.mjs #{Regexp.escape(spool)} }, service)
    assert_match(/^ReadWritePaths=#{Regexp.escape(spool)} /, service)
    assert_match(/^StateDirectoryMode=0755$/, service, "the lamp's reading, unsent.json, is read from the state directory by the coherence agent")
    assert_match(/^PathChanged=#{Regexp.escape(spool)}$/, unit("fourier-creator-canary.path"))
    assert_equal("fourier-guide", script_constant("SPOOL_GROUP"))
    assert_match(/^ExecStart=.* --profile canary --server 41chan\.net$/, service, "the sender refuses to run without a profile and a server")
  end

  # The sign-in service's Login Help notices (fourier-auth) are spooled into
  # its own folder; a second instance of the same sender drains it as
  # fourier-guide, under its own room name and state, through the group the
  # folder belongs to. The folder and the group are made on the box, not here.
  should "drain the login-notice spool with a second sender, skipped until the folder exists" do
    spool = "/var/spool/fourier-login-notices"
    service = unit("fourier-login-notices.service")

    assert_match(/^User=fourier-guide$/, service)
    assert_match(/^Group=fourier-guide$/, service)
    assert_match(/^SupplementaryGroups=auth-notices$/, service)
    assert_match(/^UMask=0022$/, service)
    assert_match(/^StateDirectory=fourier-login-notices$/, service)
    assert_match(/^StateDirectoryMode=0700$/, service, "its rooms file names whom it sends to, and nothing outside the sender reads the folder")
    assert_match(%r{^ExecStart=/usr/bin/node /srv/danbooru/current/script/creator-canary/send\.mjs #{spool} /var/lib/fourier-login-notices/rooms\.json --profile login-help --server 41chan\.net$}, service)
    assert_match(%r{^ReadWritePaths=#{spool} /run/fourier-hub$}, service)
    assert_match(/^ConditionPathIsDirectory=#{spool}$/, service)
    %w[NoNewPrivileges=yes ProtectSystem=strict ProtectHome=yes PrivateTmp=yes].each { |line| assert_match(/^#{line}$/, service) }
    assert_match(/^PathChanged=#{spool}$/, unit("fourier-login-notices.path"))
    assert_match(/^Unit=fourier-login-notices\.service$/, unit("fourier-login-notices.timer"))

    out, _err, st = Open3.capture3("bash", "-c", 'source "$1"; printf "%s\n" "${UNITS[@]}"', "bash", SCRIPT)
    assert st.success?, "could not source #{SCRIPT}"
    units = out.split
    %w[fourier-login-notices.service fourier-login-notices.path fourier-login-notices.timer].each { |name| assert_includes(units, name, "the install and the deploy's check carry every unit") }
  end

  context "the check" do
    should "pass a spool as the install leaves it" do
      FileUtils.mkdir(File.join(@dir, "receipts"))
      [@dir, File.join(@dir, "receipts")].each { |d| File.chmod(0o2770, d) }

      status, _out, err = canary(:check_spool, @dir, @uid, @group, 2770)
      assert_equal(0, status, err)
    end

    should "refuse a missing receipts directory, a wrong mode and a symlink, naming the install" do
      File.chmod(0o2770, @dir)
      status, _out, err = canary(:check_spool, @dir, @uid, @group, 2770)
      assert_equal(1, status)
      assert_match(/receipts is missing/, err)

      FileUtils.mkdir(File.join(@dir, "receipts"))
      File.chmod(0o755, File.join(@dir, "receipts"))
      status, _out, err = canary(:check_spool, @dir, @uid, @group, 2770)
      assert_equal(1, status)
      assert_match(/not '#{@uid} #{@group} 2770'/, err)

      link = File.join(Dir.mktmpdir("canary-link"), "spool")
      File.symlink(@dir, link)
      status, _out, err = canary(:check_spool, link, @uid, @group, 2770)
      assert_equal(1, status)
      assert_match(/is a symlink/, err)
      assert_match(%r{^fix: .*sudo bin/chanbooru-canary install}, err)
    ensure
      FileUtils.rm_rf(File.dirname(link)) if link
    end

    should "refuse an installed unit that is not the checkout's" do
      installed = File.join(@dir, "units")
      FileUtils.mkdir(installed)
      Dir.glob(File.join(UNITS, "*.{service,path,timer}")).each { |file| FileUtils.cp(file, installed) }
      status, _out, err = canary(:check_units, UNITS, installed)
      assert_equal(0, status, err)

      File.write(File.join(installed, "fourier-creator-canary.timer"), "changed\n")
      status, _out, err = canary(:check_units, UNITS, installed)
      assert_equal(1, status)
      assert_match(/fourier-creator-canary\.timer is missing or is not this checkout's/, err)
    end
  end

  should "be checked by the deploy before it builds or restarts anything" do
    deploy = File.read(DEPLOY)
    check = deploy.index("bin/chanbooru-canary check || die")
    assert check, "bin/chanbooru-deploy must run bin/chanbooru-canary check and die on refusal"
    assert_operator(check, :<, deploy.index(%{step "building}), "the check runs before the build")
  end
end
