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
  def secret_check(body, mode: 0o640, uid: 0, gid: 999, exists: true)
    Dir.mktmpdir do |dir|
      file = "#{dir}/redis-auth.conf"
      if exists
        File.write(file, body)
        File.chmod(mode, file)
      end
      stub = "stat() { case \"$2\" in %u) echo #{uid};; %g) echo #{gid};; *) command stat \"$@\";; esac; }"
      out, err, st = Open3.capture3("bash", "-c", "#{stub}\n#{function("secret_file_check")}\nsecret_file_check \"$1\" \"$2\" \"$3\" \"fix: the remedy.\"",
                                    "bash", file, "999", "^requirepass [0-9a-f]{32,}$")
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
      [{ mode: 0o644 }, { mode: 0o660 }, { uid: 1000 }, { gid: 0 }].each do |bad|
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

  # pg_password_check run alone, with docker answering as the box would: the
  # role's password state over the socket, and a network login that succeeds
  # only with the role's password. Returns the status, what it printed, and
  # every docker command line it ran.
  def pg_check(role_has: "t", role_password: "ab" * 16, file_password: "ab" * 16, running: true)
    Dir.mktmpdir do |dir|
      File.write("#{dir}/.env.postgres", "PGPASSWORD=#{file_password}\n")
      stub = <<~SH
        docker() {
          echo "$*" >> argv.log
          case "$*" in
            "compose ps -q postgres") #{running ? "echo abc123" : "true"} ;;
            *pg_authid*) echo "#{role_has}" ;;
            *127.0.0.1*) if [[ "$PGPASSWORD" == "#{role_password}" ]]; then echo 1; else echo 'psql: error: FATAL:  password authentication failed for user "danbooru"'; fi ;;
          esac
        }
      SH
      out, err, st = Open3.capture3("bash", "-c", "#{stub}\n#{function("pg_password_check")}\npg_password_check", chdir: dir)
      assert_empty err
      [st.exitstatus, out, File.exist?("#{dir}/argv.log") ? File.read("#{dir}/argv.log") : ""]
    end
  end

  context "the deploy's role-password check" do
    should "pass when the role has a password and postgres takes the one in .env.postgres" do
      status, out, = pg_check
      assert_equal [0, ""], [status, out]
    end

    should "refuse a role with no password, naming the ALTER ROLE line" do
      status, out, = pg_check(role_has: "f")
      assert_equal 1, status
      assert_match(/the danbooru role has no password/, out)
      assert_match(/ALTER ROLE danbooru PASSWORD/, out)
    end

    should "refuse when postgres does not take the password in .env.postgres, naming the fix" do
      status, out, = pg_check(role_password: "cd" * 16)
      assert_equal 1, status
      assert_match(/postgres refused the password in \.env\.postgres/, out)
      assert_match(/password authentication failed/, out)
      assert_match(/ALTER ROLE danbooru PASSWORD/, out)
    end

    should "refuse when postgres is not running, rather than pass" do
      status, out, = pg_check(running: false)
      assert_equal 1, status
      assert_match(/postgres is not running/, out)
    end

    should "never put the password on a command line or in its output" do
      [{}, { role_has: "f" }, { role_password: "cd" * 16 }].each do |state|
        _, out, argv = pg_check(**state, file_password: "ef" * 16)
        assert_no_match(/(ef){16}/, out, state.inspect)
        assert_no_match(/(ef){16}/, argv, state.inspect)
      end
    end
  end

  context "the deploy" do
    setup { @deploy = File.read(DEPLOY) }

    should "check the role's password before anything is built or restarted" do
      assert_includes @deploy, 'PG_ROLE_ERR="$(pg_password_check)"'
      assert_operator @deploy.index('PG_ROLE_ERR="$(pg_password_check)"'), :<, @deploy.index("# --- 2. build")
    end

    should "check both password files and that the booru holds Redis's password before building" do
      assert_includes @deploy, "secret_file_check .env.postgres 0 "
      assert_includes @deploy, "secret_file_check redis-auth.conf 999 "
      assert_includes @deploy, %q{[[ "$(sed -n 's/^requirepass //p' redis-auth.conf)" == "$(sed -n 's/^DANBOORU_REDIS_PASSWORD=//p' .env.local)" ]]}
      assert_operator @deploy.index("secret_file_check redis-auth.conf"), :<, @deploy.index("# --- 2. build")
    end

    should "send redis-cli the password from inside the container, never on its command line" do
      body = function("redis_cli")
      assert_includes body, 'REDISCLI_AUTH="$(sed -n "s/^requirepass //p" /usr/local/etc/redis/auth.conf)"'
      assert_includes @deploy, '"$(redis_cli SAVE | tr -d'
      assert_equal ["PING"], @deploy.scan(/docker compose exec -T redis redis-cli (\w+)/).flatten, "a redis-cli call without the password"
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
