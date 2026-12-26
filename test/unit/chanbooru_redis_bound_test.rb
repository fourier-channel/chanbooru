require "test_helper"

# The booru's Redis is bounded (coordinator #2935, roadmap ops.53): it ran with
# no cap and noeviction, so a keyspace that grows with traffic would grow until
# the box's OOM killer stepped in. Everything in it is a cache that rebuilds
# from Postgres, a webhook replay key, or a short-lived token (PasswordReveal),
# so evicting the least recently used key is a recompute, never a loss of
# record.
class ChanbooruRedisBoundTest < ActiveSupport::TestCase
  COMPOSE = Rails.root.join("docker-compose.yaml").to_s
  DEPLOY = Rails.root.join("bin/chanbooru-deploy").to_s

  def redis_settings
    command = Array(YAML.load_file(COMPOSE, aliases: true).dig("services", "redis", "command"))
    assert_equal "redis-server", command.first, "the redis service must run the server: #{command.inspect}"
    command.drop(1).each_slice(2).to_h do |flag, setting|
      assert_match(/\A--[a-z-]+\z/, flag, "redis command: #{command.inspect}")
      [flag.delete_prefix("--"), setting]
    end
  end

  context "the production redis" do
    should "run with a memory cap and evict the least recently used key at it" do
      assert_equal({ "maxmemory" => "536870912", "maxmemory-policy" => "allkeys-lru" }, redis_settings.slice("maxmemory", "maxmemory-policy"))
    end
  end

  context "the deploy" do
    should "read every declared redis setting back from the running server" do
      deploy = File.read(DEPLOY)
      assert_includes deploy, '["services"]["redis"]["command"]'
      assert_includes deploy, 'redis_cli CONFIG GET "$REDIS_NAME"'
      assert_includes deploy, '[[ "$REDIS_HAVE" == "$REDIS_WANT" ]]'
      assert_operator deploy.index("REDIS_DECLARED="), :>, deploy.index("front page 200"), "the booru is verified first"
    end
  end
end
