# The cache store is chosen while Rails boots, before autoloading runs.
require_relative "../../app/logical/redis_connection"

Rails.application.configure do
  if Danbooru.config.redis_url.blank? || Rails.env.test?
    cache_config = [:memory_store, { size: 32.megabytes }]
  else
    cache_config = [:redis_cache_store, RedisConnection.cache_options]
  end

  cache_store = ActiveSupport::Cache.lookup_store(cache_config)

  config.cache_store = cache_store
  config.action_controller.cache_store = cache_store
  Rails.cache = cache_store
end
