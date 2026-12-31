require "test_helper"
require "open3"

# The production Postgres and Redis ask every client for a password. Postgres
# trusted every connection (POSTGRES_HOST_AUTH_METHOD=trust is also the
# running server's rule when no hba_file is given) and Redis had no
# requirepass, so anything that reached either on the compose network read and
# wrote the booru's whole database and cache. Now: Postgres trusts only its
# local socket (docker compose exec, run by root) and asks a password of every
# network connection; Redis asks every client. The passwords live in two
# gitignored files beside docker-compose.yaml, never in a URL.
class ChanbooruServiceAuthTest < ActiveSupport::TestCase
  COMPOSE = Rails.root.join("docker-compose.yaml").to_s
  DEPLOY = Rails.root.join("bin/chanbooru-deploy").to_s
  HBA = Rails.root.join("config/postgres/pg_hba.conf").to_s

  def compose
    @compose ||= YAML.load_file(COMPOSE, aliases: true)
  end

  def service(name)
    compose.dig("services", name) || flunk("docker-compose.yaml has no #{name} service")
  end

  def mount(service_name, source)
    Array(service(service_name)["configs"]).find { |c| c.is_a?(Hash) && c["source"] == source }
  end

  def function(name)
    source = File.read(DEPLOY)[/^#{name}\(\) \{\n.*?^\}\n/m]
    assert source, "bin/chanbooru-deploy has no #{name} function"
    source
  end

  # secret_file_check run alone, with stat answering the owner and group the
  # box would show (the test container cannot chown to root).
  def secret_check(body, mode: 0o640, uid: 0, gid: 64_570, exists: true)
    Dir.mktmpdir do |dir|
      file = "#{dir}/redis-auth.conf"
      if exists
        File.write(file, body)
        File.chmod(mode, file)
      end
      stub = "stat() { case \"$2\" in %u) echo #{uid};; %g) echo #{gid};; *) command stat \"$@\";; esac; }"
      out, err, st = Open3.capture3("bash", "-c", "#{stub}\n#{function("secret_file_check")}\nsecret_file_check \"$1\" \"$2\" \"$3\" \"fix: the remedy.\"",
                                    "bash", file, "64570", "^requirepass [0-9a-f]{32,}$")
      assert_empty err
      [st.exitstatus, out]
    end
  end

  context "Postgres" do
    should "run the tracked pg_hba.conf, mounted read-only from the checkout" do
      assert_includes Array(service("postgres")["command"]), "hba_file=/etc/postgresql/pg_hba.conf"
      assert_equal "/etc/postgresql/pg_hba.conf", mount("postgres", "postgres_hba")&.dig("target")
      assert_equal "config/postgres/pg_hba.conf", compose.dig("configs", "postgres_hba", "file")
    end

    should "trust only the local socket and ask a password of every network connection" do
      rules = File.readlines(HBA).map(&:strip).reject { |l| l.empty? || l.start_with?("#") }.map(&:split)
      assert_equal [%w[local all all trust]], rules.select { |r| r.first == "local" }
      network = rules.reject { |r| r.first == "local" }
      assert_equal %w[0.0.0.0/0 ::/0], network.pluck(3)
      network.each { |r| assert_equal "scram-sha-256", r.last, "pg_hba.conf rule #{r.join(" ")}" }
    end

    should "give the booru and the archives service the role's password from .env.postgres, never in a URL" do
      %w[danbooru cron jobs archives-service].each do |name|
        assert_includes Array(service(name)["env_file"]), ".env.postgres", "#{name} has no .env.postgres"
      end
      assert_nil URI.parse(service("danbooru").dig("environment", "DATABASE_URL")).password
      assert_includes service("archives-service")["command"].last, 'POSTGRES_PASSWORD="$$PGPASSWORD" exec '
      assert_not service("archives-service").fetch("environment", {}).key?("POSTGRES_PASSWORD"), "a literal password in compose"
    end
  end

  context "Redis" do
    should "include the gitignored redis-auth.conf, mounted read-only" do
      command = Array(service("redis")["command"])
      assert_equal "/usr/local/etc/redis/auth.conf", command[command.index("--include") + 1]
      assert_equal "/usr/local/etc/redis/auth.conf", mount("redis", "redis_auth")&.dig("target")
      assert_equal "redis-auth.conf", compose.dig("configs", "redis_auth", "file")
    end

    should "be reached by a URL with no password in it" do
      assert_nil URI.parse(service("danbooru").dig("environment", "DANBOORU_REDIS_URL")).password
    end

    # redis-auth.conf is owner 0, gid 64570, mode 0640. Run as root, the image's
    # entrypoint would drop to its own group 999 and could not read it.
    should "run as uid 999 with the password file's group, 64570" do
      assert_equal "999:64570", service("redis")["user"]
    end
  end

  context "the password files" do
    should "be gitignored" do
      lines = Rails.root.join(".gitignore").readlines.map(&:strip)
      assert_includes lines, "/redis-auth.conf"
      assert_includes lines, ".env.*"
      assert_empty lines.grep(/\A!.*(redis-auth|env\.postgres)/), "a later rule un-ignores a password file"
    end
  end

  context "the deploy's password-file check" do
    should "pass a root file of the right group, mode 0640, holding the line" do
      assert_equal [0, ""], secret_check("requirepass #{"ab" * 16}\n")
    end

    should "refuse a missing file, naming it and the fix" do
      status, out = secret_check("", exists: false)
      assert_equal 1, status
      assert_match(/redis-auth\.conf is missing\. fix: the remedy\./, out)
    end

    should "refuse a file others can read, one not root's, and one of another group" do
      [{ mode: 0o644 }, { mode: 0o660 }, { uid: 1000 }, { gid: 0 }, { gid: 999 }].each do |bad|
        status, out = secret_check("requirepass #{"ab" * 16}\n", **bad)
        assert_equal 1, status, bad.inspect
        assert_match(/readable by no one else.*fix: the remedy\./, out)
      end
    end

    should "refuse a file without the line, and never print the file's contents" do
      status, out = secret_check("requirepass short-and-secret\n")
      assert_equal 1, status
      assert_match(/has no line matching/, out)
      assert_no_match(/short-and-secret/, out)
    end
  end

  # What a real postgres 16 stored for the made-up password "ab" * 16: the
  # check is held to postgres's own verifier, not only to the one #scram makes.
  POSTGRES_VERIFIER = "SCRAM-SHA-256$4096:4romqXvAbe7/WvYf/e21GQ==$25Dgulpc0sq7LKC9x+1H6prYs+9Ywwcn5HxV8m6nIA0=:7nAC0lu5lZ2foB0c/py69PCcaBTCo9e0nKz+tu03pCk="

  # A SCRAM-SHA-256 verifier as postgres stores one (RFC 5802, RFC 7677).
  def scram(password, salt: "made-up-salt-16b", iterations: 4096)
    salted = OpenSSL::KDF.pbkdf2_hmac(password, salt: salt, iterations: iterations, length: 32, hash: "sha256")
    client = OpenSSL::HMAC.digest("SHA256", salted, "Client Key")
    server = OpenSSL::HMAC.digest("SHA256", salted, "Server Key")
    "SCRAM-SHA-256$#{iterations}:#{Base64.strict_encode64(salt)}$#{Base64.strict_encode64(OpenSSL::Digest::SHA256.digest(client))}:#{Base64.strict_encode64(server)}"
  end

  # pg_password_check run alone, with docker answering as the box would. The
  # script it sends into the postgres container runs here with the real perl,
  # and a stand-in psql answering the role's stored password. The network
  # login takes only the role's password, or any password when the server
  # still trusts everyone (trusting:), as production's does before the
  # rollout. Returns the status, what it printed, and every docker command
  # line it ran.
  def pg_check(role_password: "ab" * 16, role_stored: scram(role_password), file_password: "ab" * 16, running: true, trusting: false, psql_fails: false)
    Dir.mktmpdir do |dir|
      File.write("#{dir}/.env.postgres", "PGPASSWORD=#{file_password}\n")
      File.write("#{dir}/stored", role_stored)
      FileUtils.mkdir("#{dir}/bin")
      File.write("#{dir}/bin/psql", psql_fails ? "#!/bin/sh\necho 'psql: error: connection to server on socket failed'\nexit 2\n" : "#!/bin/sh\ncat '#{dir}/stored'\n")
      File.chmod(0o755, "#{dir}/bin/psql")
      stub = <<~SH
        docker() {
          echo "$*" >> argv.log
          case "$*" in
            "compose ps -q postgres") #{running ? "echo abc123" : "true"} ;;
            "compose exec -T -e PGPASSWORD postgres sh") PATH="$PWD/bin:$PATH" sh ;;
            *127.0.0.1*) if #{trusting ? "true" : "false"} || [[ "$PGPASSWORD" == "#{role_password}" ]]; then echo 1; else echo 'psql: error: FATAL:  password authentication failed for user "danbooru"'; fi ;;
          esac
        }
      SH
      out, err, st = Open3.capture3("bash", "-c", "#{stub}\n#{function("pg_password_check")}\npg_password_check", chdir: dir)
      assert_empty err
      [st.exitstatus, out, File.exist?("#{dir}/argv.log") ? File.read("#{dir}/argv.log") : ""]
    end
  end

  context "the deploy's role-password check" do
    should "pass when the role's stored password is the one in .env.postgres and postgres takes it" do
      status, out, = pg_check
      assert_equal [0, ""], [status, out]
    end

    should "pass against the verifier a real postgres stored" do
      status, out, = pg_check(role_stored: POSTGRES_VERIFIER, trusting: true)
      assert_equal [0, ""], [status, out]
    end

    should "refuse a wrong file even while the server still trusts every connection" do
      [scram("cd" * 16), POSTGRES_VERIFIER].each do |stored|
        status, out, = pg_check(role_stored: stored, file_password: "ef" * 16, trusting: true)
        assert_equal 1, status
        assert_match(/the password in \.env\.postgres is not the danbooru role's/, out)
        assert_match(/ALTER ROLE danbooru PASSWORD/, out)
      end
    end

    should "refuse a role with no password, naming the ALTER ROLE line" do
      status, out, = pg_check(role_stored: "", trusting: true)
      assert_equal 1, status
      assert_match(/the danbooru role has no password/, out)
      assert_match(/ALTER ROLE danbooru PASSWORD/, out)
    end

    should "refuse a password stored as md5, naming it" do
      status, out, = pg_check(role_stored: "md5#{"0" * 32}", trusting: true)
      assert_equal 1, status
      assert_match(/stored as md5/, out)
      assert_match(/ALTER ROLE danbooru PASSWORD/, out)
    end

    should "refuse a stored password it cannot read, naming that and not printing it" do
      ["SCRAM-SHA-256$4096:not base64!$x:y", "SCRAM-SHA-1$4096:abc=$def=:ghi=", "something else"].each do |stored|
        status, out, = pg_check(role_stored: stored, trusting: true)
        assert_equal 1, status, stored
        assert_match(/in a form this check cannot read/, out)
        assert_not_includes out, stored
      end
    end

    should "refuse a password outside printable ASCII, which it cannot compare" do
      status, out, = pg_check(role_password: "caf\u00e9" * 8, file_password: "caf\u00e9" * 8, trusting: true)
      assert_equal 1, status
      assert_match(/printable ASCII/, out)
    end

    should "refuse when the socket question fails, saying what psql answered" do
      status, out, = pg_check(psql_fails: true)
      assert_equal 1, status
      assert_match(/could not read the danbooru role's password.*connection to server on socket failed/, out)
    end

    should "refuse when the stored password matches but postgres does not take it over the network" do
      status, out, = pg_check(role_password: "cd" * 16, role_stored: scram("ab" * 16))
      assert_equal 1, status
      assert_match(/postgres refused the password in \.env\.postgres/, out)
      assert_match(/password authentication failed/, out)
    end

    should "refuse when postgres is not running, rather than pass" do
      status, out, = pg_check(running: false)
      assert_equal 1, status
      assert_match(/postgres is not running/, out)
    end

    should "name a fix that keeps a mistyped line out of postgres's log" do
      _, out, = pg_check(role_stored: "")
      assert_match(/SET log_min_error_statement = panic;\\nALTER ROLE danbooru PASSWORD/, out)
    end

    should "never put the password or the stored verifier on a command line or in its output" do
      [{}, { role_stored: "" }, { role_password: "cd" * 16 }, { trusting: true, role_password: "cd" * 16 }].each do |state|
        stored = state.fetch(:role_stored) { scram(state.fetch(:role_password, "ab" * 16)) }
        _, out, argv = pg_check(**state, file_password: "ef" * 16)
        [out, argv].each do |text|
          assert_no_match(/(ef){16}/, text, state.inspect)
          assert_not_includes text, stored.split("$").last, state.inspect if stored.present?
        end
      end
    end
  end

  # redis_save_before_recreate run alone, with docker answering as the box
  # would. The redis running before the first release with a password has no
  # /usr/local/etc/redis/auth.conf mounted and asks no password (found
  # 2026-12-31: the deploy stopped at its SAVE, sed could not read the file).
  # file: what the container's file probe prints (present or absent), or
  # :paused (docker exec cannot run it and exits 1, as test -f does for a
  # missing file; measured on the rehearsal 2026-12-31), or an Integer docker
  # exits with printing nothing. ping: what a redis-cli PING with no password
  # answers (nil: docker exec fails with 125).
  # Returns the status, what it printed, and every docker command line it ran.
  def redis_save(file: "present", ping: "PONG", authed_ping: "PONG", authed_answer: "OK", plain_answer: "OK")
    case file
    when :paused then probe = %{echo "Error response from daemon: Container 98a1349e6f8b is paused, unpause the container before exec" >&2; return 1}
    when Integer then probe = "return #{file}"
    else probe = %{echo "#{file}"}
    end
    Dir.mktmpdir do |dir|
      stub = <<~SH
        docker() {
          echo "$*" >> argv.log
          case "$*" in
            "compose exec -T redis sh -c if [ -f /usr/local/etc/redis/auth.conf ]; then echo present; else echo absent; fi") #{probe} ;;
            "compose exec -T redis sh -c "*" PING") echo "#{authed_ping}" ;;
            "compose exec -T redis sh -c "*" SAVE") echo "#{authed_answer}" ;;
            "compose exec -T redis redis-cli PING") #{ping.nil? ? "return 125" : %{echo "#{ping}"}} ;;
            "compose exec -T redis redis-cli SAVE") echo "#{plain_answer}" ;;
            *) echo "unexpected docker $*" >&2; return 99 ;;
          esac
        }
      SH
      out, err, st = Open3.capture3("bash", "-c", "#{stub}\n#{function("redis_cli")}\n#{function("redis_access")}\n#{function("redis_save_before_recreate")}\nredis_save_before_recreate", chdir: dir)
      assert_empty err
      [st.exitstatus, out, File.exist?("#{dir}/argv.log") ? File.read("#{dir}/argv.log") : ""]
    end
  end

  context "the deploy's redis dump before recreating" do
    should "dump with the password when the running redis has its password file" do
      status, out, argv = redis_save
      assert_equal 0, status, out
      assert_equal %w[PING SAVE], argv.lines.grep(/sh -c .*redis-cli/).map { |line| line.split.last }
      assert_not_includes argv, "compose exec -T redis redis-cli SAVE"
    end

    should "refuse, and never dump, when the running redis does not take the password in its file" do
      status, out, argv = redis_save(authed_ping: "WRONGPASS invalid username-password pair or user is disabled.")
      assert_equal 1, status
      assert_match(/WRONGPASS/, out)
      assert_not_includes argv, "SAVE"
    end

    should "dump without a password, and say so, when the running redis predates its password file and asks none" do
      status, out, argv = redis_save(file: "absent")
      assert_equal 0, status, out
      assert_equal "compose exec -T redis sh -c if [ -f /usr/local/etc/redis/auth.conf ]; then echo present; else echo absent; fi\ncompose exec -T redis redis-cli PING\ncompose exec -T redis redis-cli SAVE\n", argv
      assert_match(/without its password file/, out)
    end

    should "refuse, and never dump, when there is no password file but the running redis asks a password" do
      status, out, argv = redis_save(file: "absent", ping: "NOAUTH Authentication required.")
      assert_equal 1, status
      assert_match(/NOAUTH Authentication required/, out)
      assert_not_includes argv, "SAVE"
    end

    should "refuse, and never dump, when the passwordless PING cannot run" do
      status, out, argv = redis_save(file: "absent", ping: nil)
      assert_equal 1, status
      assert_match(/answered ''/, out)
      assert_not_includes argv, "SAVE"
    end

    should "refuse when the dump does not answer OK, naming the answer, either way" do
      status, out, = redis_save(authed_answer: "ERR busy")
      assert_equal 1, status
      assert_match(/ERR busy/, out)
      status, out, = redis_save(file: "absent", plain_answer: "NOAUTH Authentication required.")
      assert_equal 1, status
      assert_match(/NOAUTH Authentication required/, out)
      assert_match(/\Aredis-cli SAVE answered 'NOAUTH/, out, "the refusal opens with its cause, not the note about the missing file")
      assert_match(/without its password file/, out)
    end

    should "refuse when it cannot ask whether the file is there, rather than dump without a password" do
      status, out, argv = redis_save(file: 125)
      assert_equal 1, status
      assert_match(/125/, out)
      assert_not_includes argv, "SAVE"
      assert_equal 1, argv.lines.size, argv
    end

    should "refuse naming docker's own error, never as a missing file, when the running redis is paused" do
      status, out, argv = redis_save(file: :paused)
      assert_equal 1, status
      assert_match(/could not ask the running redis/, out)
      assert_match(/is paused, unpause the container before exec/, out)
      assert_no_match(/redis has no/, out)
      assert_equal 1, argv.lines.size, argv
    end
  end

  # put_back or live_release run alone. running: what `docker compose ps -q
  # --status running danbooru` prints; revision: what the app container's
  # /danbooru/REVISION answers (nil: the exec fails); link: the release
  # `current` names (nil: none); installed: the release directories present,
  # each holding its name's first letter forty times as its REVISION.
  def run_live(name, running: "abc123", revision: "a" * 40, link: "b" * 12, installed: ["a" * 12, "b" * 12])
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p("#{dir}/bin")
      File.write("#{dir}/bin/chanbooru-release", link.nil? ? "#!/bin/sh\necho 'FAIL: no current release' >&2\nexit 1\n" : "#!/bin/sh\n[ \"$1\" = current ] && echo #{link}\n")
      File.chmod(0o755, "#{dir}/bin/chanbooru-release")
      installed.each { |release| FileUtils.mkdir_p("#{dir}/releases/#{release}") && File.write("#{dir}/releases/#{release}/REVISION", "#{release[0] * 40}\n") }
      stub = <<~SH
        docker() {
          echo "$*" >> argv.log
          case "$*" in
            "compose ps -q --status running danbooru") echo "#{running}" ;;
            "compose exec -T danbooru cat /danbooru/REVISION") #{revision.nil? ? %{echo "service not running" >&2; return 1} : %{printf '%s\\r\\n' "#{revision}"}} ;;
            *) echo "unexpected docker $*" >&2; return 99 ;;
          esac
        }
      SH
      release_revision = File.read(DEPLOY)[/^release_revision\(\) \{.*\}$/] || flunk("bin/chanbooru-deploy has no release_revision function")
      script = [stub, release_revision, function("live_release"), function("put_back"), name].join("\n")
      out, err, st = Open3.capture3({ "CHANBOORU_RELEASES_ROOT" => dir }, "bash", "-c", script, chdir: dir)
      assert_not_includes err, "unexpected docker"
      [st.exitstatus, out]
    end
  end

  def put_back(**)
    run_live("put_back", **)
  end

  # What is live when a deploy starts is what the running app container
  # serves. A deploy that stopped after activating left the link on a release
  # no container runs; rerun, the announcement read that link as "live" and
  # announced nothing (2026-12-31).
  context "the deploy's live release" do
    should "name the commit the running app container serves, in full, not the one the link names" do
      status, out = run_live("live_release", revision: "a" * 40, link: "b" * 12)
      assert_equal 0, status, out
      assert_equal "#{"a" * 40} read from the running app container", out.strip
    end

    should "read the link's release only when no app container runs, and say so" do
      status, out = run_live("live_release", running: "", link: "b" * 12)
      assert_equal 0, status, out
      assert_equal "#{"b" * 40} no app container runs, so read from the release link", out.strip
    end

    should "print nothing when no app container runs and no release is live" do
      status, out = run_live("live_release", running: "", link: nil)
      assert_equal 0, status, out
      assert_equal "", out
    end

    should "refuse when the running app container cannot name its release" do
      status, out = run_live("live_release", revision: nil)
      assert_equal 1, status
      assert_match(%r{/danbooru/REVISION}, out)
      assert_match(/docker compose logs danbooru/, out)
    end

    should "refuse when the link's release holds no REVISION" do
      status, out = run_live("live_release", running: "", link: "c" * 12, installed: [])
      assert_equal 1, status
      assert_includes out, "c" * 12
    end
  end

  # A deploy that stopped after activating moved the link to a release no
  # container runs; rerun, it found that release on the link and told the
  # operator to "put back" the one already there (coordinator, 2026-12-31).
  context "the deploy's put-back release" do
    should "name the release the running app container serves, not the one the link names" do
      status, out = put_back(revision: "a" * 40, link: "b" * 12)
      assert_equal 0, status, out
      assert_includes out, "sudo bin/chanbooru-release activate #{"a" * 12}"
      assert_includes out, "read from the running app container"
      assert_not_includes out, "b" * 12
    end

    should "fall back to the link only when no app container runs, and say so" do
      status, out = put_back(running: "", link: "b" * 12)
      assert_equal 0, status, out
      assert_includes out, "sudo bin/chanbooru-release activate #{"b" * 12}"
      assert_match(/no app container runs, so read from the release link/, out)
    end

    should "say there is nothing to put back when no container runs and no release is live, with no command" do
      status, out = put_back(running: "", link: nil)
      assert_equal 0, status, out
      assert_match(/nothing to put back/, out)
      assert_not_includes out, "activate"
    end

    should "refuse when the running app container cannot name its release" do
      status, out = put_back(revision: nil)
      assert_equal 1, status
      assert_match(%r{/danbooru/REVISION}, out)
      assert_match(/docker compose logs danbooru/, out)
      status, = put_back(revision: "not-a-sha")
      assert_equal 1, status
    end

    should "name the install too when the running release is no longer installed" do
      status, out = put_back(revision: "c" * 40, installed: ["b" * 12])
      assert_equal 0, status, out
      assert_includes out, "sudo bin/chanbooru-release install #{"c" * 40} && sudo bin/chanbooru-release activate #{"c" * 12}"
    end
  end

  context "the deploy" do
    setup { @deploy = File.read(DEPLOY) }

    should "check the role's password before anything is built or restarted" do
      assert_includes @deploy, 'PG_ROLE_ERR="$(pg_password_check)"'
      assert_operator @deploy.index('PG_ROLE_ERR="$(pg_password_check)"'), :<, @deploy.index("# --- 2. build")
    end

    should "ask how the running redis is reached before anything is built or a release activated" do
      assert_includes @deploy, 'REDIS_ACCESS="$(redis_access)" || die "$REDIS_ACCESS Nothing was built or restarted."'
      assert_operator @deploy.index('REDIS_ACCESS="$(redis_access)"'), :<, @deploy.index("# --- 2. build")
      assert_operator @deploy.index('REDIS_ACCESS="$(redis_access)"'), :<, @deploy.index('bin/chanbooru-release install "$TARGET"')
      assert_includes function("redis_save_before_recreate"), '"$(redis_access)"'
    end

    # The dump runs after the new release is activated, so a refusal there
    # leaves the link on a release no container runs (2026-12-31).
    should "ask which release to put back before anything is built or activated, and name it in every refusal after the activate" do
      ask = 'if PUT_BACK="$(put_back)"; then'
      assert_includes @deploy, ask
      assert_operator @deploy.index(ask), :<, @deploy.index("# --- 2a.")
      assert_operator @deploy.index(ask), :<, @deploy.index('bin/chanbooru-release install "$TARGET"')
      assert_operator @deploy.index(ask), :<, @deploy.index('bin/chanbooru-release activate "$PREV"')
      assert_not_includes @deploy, "LIVE_BEFORE"
      save_die = @deploy.lines.grep(/SAVE_ERR="\$\(redis_save_before_recreate\)"/).join
      assert_includes save_die, "$PUT_BACK"
      app_die = @deploy.lines.grep(/up -d --force-recreate danbooru cron jobs nginx \|\|/).join
      assert_includes app_die, "$PUT_BACK"
      assert_includes app_die, "may already have been recreated"
    end

    # A rollback is the emergency path: a running app that cannot name its
    # release must not block it for the sake of a sentence (#4622).
    should "refuse a deploy when what to put back cannot be read, and let a rollback go on saying so" do
      block = @deploy[/^if PUT_BACK="\$\(put_back\)"; then\n.*?^fi$/m] || flunk("bin/chanbooru-deploy has no put_back block")
      run = lambda do |rollback|
        script = <<~SH
          put_back() { echo "The running app container did not name its release."; return 1; }
          die() { echo "DIE: $*"; exit 1; }
          ROLLBACK=#{rollback}
          #{block}
          echo "went on; PUT_BACK=$PUT_BACK"
        SH
        out, _err, st = Open3.capture3("bash", "-c", script)
        [st.exitstatus, out]
      end
      status, out = run.call(0)
      assert_equal 1, status, out
      assert_match(/DIE: The running app container did not name its release\. Nothing was built or restarted\./, out)
      status, out = run.call(1)
      assert_equal 0, status, out
      assert_no_match(/DIE/, out)
      assert_match(/did not name its release\. The rollback goes on without it\./, out)
      assert_match(/went on; PUT_BACK=what was live could not be read before this rollback/, out)
    end

    should "announce since the commit the running booru serves, not the one the link names" do
      section = @deploy[/^# --- 1d\. .*?# --- 2a\./m]
      assert section, "bin/chanbooru-deploy has no section 1d before 2a"
      assert_includes section, '"$(live_release)"'
      assert_not_includes section, "chanbooru-release current"
      assert_includes function("put_back"), '"$(live_release)"'
    end

    should "check both password files and that the booru holds Redis's password before building" do
      assert_includes @deploy, "secret_file_check .env.postgres 0 "
      assert_includes @deploy, "secret_file_check redis-auth.conf 64570 "
      assert_includes @deploy, %q{[[ "$(sed -n 's/^requirepass //p' redis-auth.conf)" == "$(sed -n 's/^DANBOORU_REDIS_PASSWORD=//p' .env.local)" ]]}
      assert_operator @deploy.index("secret_file_check redis-auth.conf"), :<, @deploy.index("# --- 2. build")
    end

    should "send redis-cli the password from inside the container, never on its command line" do
      body = function("redis_cli")
      assert_includes body, 'REDISCLI_AUTH="$(sed -n "s/^requirepass //p" /usr/local/etc/redis/auth.conf)"'
      assert_includes function("redis_save_before_recreate"), '"$(redis_cli SAVE | tr -d'
      # PING and SAVE: only against a redis that has no password file and
      # answers PONG without one (above); the last PING expects NOAUTH.
      assert_equal %w[PING SAVE PING], @deploy.scan(/docker compose exec -T redis redis-cli (\w+)/).flatten, "a redis-cli call without the password"
    end

    should "read back every redis setting but the include" do
      assert_includes @deploy, 'zip(c[1::2], c[2::2]) if f != "--include"'
    end

    should "prove after the restart that both servers refuse a client with no password" do
      assert_includes @deploy, '[[ "$REDIS_NOAUTH" == NOAUTH* ]]'
      assert_includes @deploy, "psql -h 127.0.0.1 -U danbooru -d postgres -w"
      assert_includes @deploy, '[[ "$PG_NOAUTH" == *"no password supplied"* ]]'
      assert_operator @deploy.index("PG_NOAUTH="), :>, @deploy.index("front page 200"), "the booru is verified first"
    end
  end
end
