# frozen_string_literal: true

class HealthController < ApplicationController
  respond_to :html, :json, :xml

  # Don't load current user in order to avoid making any database calls during health checks.
  anonymous_only

  after_action :skip_authorization

  # /up. Fork: 503 while the live settings file is broken and the last good
  # copy is in force (Danbooru::LiveSettings; Developer, 2026-12-19), so
  # coherence's chanbooru-up lamp goes red. The fault and its fix go to the
  # log; this answer names no path.
  def show
    if Danbooru::LiveSettings.fault
      render plain: "live settings file is broken; the last good copy is in force until it is fixed (the booru's log names the fault and the fix)\n", status: 503
    else
      head 204
    end
  end

  # /up/postgres
  def postgres
    status = ServerStatus.new.postgres_up? ? 204 : 503
    head status
  end

  # /up/redis
  def redis
    status = ServerStatus.new.redis_up? ? 204 : 503
    head status
  end
end
