# frozen_string_literal: true

class HealthController < ApplicationController
  respond_to :html, :json, :xml

  # Don't load current user in order to avoid making any database calls during health checks.
  anonymous_only

  after_action :skip_authorization

  # /up. Fork: while the live settings file is broken and the last good copy
  # is in force (Danbooru::LiveSettings; Developer, 2026-12-19, D-614392), a
  # health document in the shape coherence's http probe reads, as
  # fourier-auth's /healthz: the chanbooru-up lamp goes red with the fault and
  # its fix. It names no path and no value; the log has the fault in full.
  def show
    lamp = Danbooru::LiveSettings.lamp
    if lamp
      render json: { status: "red", service: "chanbooru", checks: [{ id: "live-settings", label: "live settings file", level: "red", detail: lamp }] }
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
