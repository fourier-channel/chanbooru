# frozen_string_literal: true

# How the booru reaches its Redis. The Redis asks for a password
# (requirepass), so every client is made here and sends
# Danbooru.config.redis_password beside the URL, never inside it.
#
# The cache stops a request whose Redis refuses the booru's password, with the
# remedy, rather than letting the booru run on without its cache. A Redis that
# is only down still misses quietly, as upstream does.
module RedisConnection
  class Refused < StandardError; end

  REMEDY = "Fix: DANBOORU_REDIS_PASSWORD in .env.local must equal the requirepass line of redis-auth.conf " \
           "(both gitignored, beside docker-compose.yaml); then run " \
           "`docker compose up -d --force-recreate danbooru cron jobs`."

  module_function

  # @return [Hash] the URL and the password for a Redis client.
  def options
    { url: Danbooru.config.redis_url, password: Danbooru.config.redis_password.presence }
  end

  # @return [Redis] a new client for the booru's Redis.
  def client
    ::Redis.new(**options)
  end

  # @return [Hash] the options for Rails' Redis cache store.
  def cache_options
    options.merge(
      namespace: nil,
      connect_timeout: 30, # default: 20 seconds
      write_timeout: 0.5, # default: 1 second
      read_timeout: 0.5, # default: 1 second
      reconnect_attempts: 0, # default: 0
      error_handler: lambda { |method:, returning:, exception:|
        if exception.message.start_with?("NOAUTH", "WRONGPASS")
          raise Refused, "Redis refused the booru (#{exception.message}). The booru does not run without its cache. #{REMEDY}"
        end

        DanbooruLogger.log(exception, method: method, returning: returning)
      },
    )
  end
end
