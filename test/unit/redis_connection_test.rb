# frozen_string_literal: true

require "test_helper"

# The booru's Redis asks for a password (requirepass). Every client the booru
# makes sends Danbooru.config.redis_password beside the URL, never in it, and
# a Redis that refuses the booru stops the request with the remedy instead of
# letting the booru run on without its cache. A Redis that is only down still
# misses quietly, as upstream does.
class RedisConnectionTest < ActiveSupport::TestCase
  # A local stand-in for a Redis that refuses its client: every command it
  # reads is answered with `reply`, as a server with requirepass answers. The
  # lines it read are yielded too, so a test can see what the client sent.
  def refusing_redis(reply)
    server = TCPServer.new("127.0.0.1", 0)
    received = Queue.new
    acceptor = Thread.new do
      loop do
        Thread.new(server.accept) do |client|
          while (line = client.gets)
            received << line.chomp
            next unless line.start_with?("*")

            # Read the whole command before answering it, so every line the
            # client sent is in `received` before the client hears the reply.
            (line[1..].to_i * 2).times { received << client.gets.to_s.chomp }
            client.write("#{reply}\r\n")
          end
        rescue IOError, SystemCallError
          nil
        ensure
          client.close
        end
      end
    rescue IOError, SystemCallError
      nil
    end
    yield "redis://127.0.0.1:#{server.addr[1]}", received
  ensure
    server&.close
    acceptor&.kill
  end

  def lines_of(queue) = Array.new(queue.size) { queue.pop }

  def cache(url, password)
    ActiveSupport::Cache::RedisCacheStore.new(**RedisConnection.cache_options, url: url, password: password)
  end

  context "the cache" do
    should "stop with the remedy when Redis refuses the booru's password" do
      refusing_redis("-WRONGPASS invalid username-password pair or user is disabled.") do |url, _|
        error = assert_raises(RedisConnection::Refused) { cache(url, "wrong").read("key") }

        assert_match(/WRONGPASS/, error.message)
        assert_match(/does not run without its cache/, error.message)
        assert_match(/DANBOORU_REDIS_PASSWORD/, error.message)
      end
    end

    should "stop with the remedy when Redis asks for a password the booru did not send" do
      refusing_redis("-NOAUTH Authentication required.") do |url, _|
        error = assert_raises(RedisConnection::Refused) { cache(url, nil).write("key", "value") }

        assert_match(/NOAUTH/, error.message)
        assert_match(/DANBOORU_REDIS_PASSWORD/, error.message)
      end
    end

    should "only miss when Redis is down" do
      server = TCPServer.new("127.0.0.1", 0)
      port = server.addr[1]
      server.close

      assert_nil(cache("redis://127.0.0.1:#{port}", "secret").read("key"))
    end
  end

  context "the clients" do
    should "carry the password beside the URL, never in it" do
      Danbooru.config.stubs(:redis_url).returns("redis://redis:6379")
      Danbooru.config.stubs(:redis_password).returns("s3cret-value")

      assert_equal({ url: "redis://redis:6379", password: "s3cret-value" }, RedisConnection.options)
      assert_equal("s3cret-value", RedisConnection.cache_options[:password])
    end

    should "send no password when none is configured" do
      Danbooru.config.stubs(:redis_url).returns("redis://redis:6379")
      Danbooru.config.stubs(:redis_password).returns("")

      assert_nil(RedisConnection.options[:password])
    end

    should "send the password from PasswordReveal and saved searches" do
      refusing_redis("-WRONGPASS invalid username-password pair or user is disabled.") do |url, received|
        Danbooru.config.stubs(:redis_url).returns(url)
        Danbooru.config.stubs(:redis_password).returns("s3cret-value")
        assert_raises(Redis::BaseError) { PasswordReveal.redis.ping }
        # SavedSearch.redis is memoized on the class; its body is what is tested.
        assert_raises(Redis::BaseError) { SavedSearch._unmemoized_redis.ping }

        assert_equal(2, lines_of(received).count("s3cret-value"))
      end
    end
  end
end
