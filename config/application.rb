# This file runs after config/boot.rb and before config/environment.rb. It loads
# Rails, loads the gems, loads the Danbooru configuration, and does some basic
# Rails configuration.
#
# @see https://guides.rubyonrails.org/initialization.html

require_relative "boot"

require "rails"
# Pick the frameworks you want:
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
# require "active_storage/engine"
require "action_controller/railtie"
require "action_mailer/railtie"
# require "action_mailbox/engine"
# require "action_text/engine"
require "action_view/railtie"
# require "action_cable/engine"
require "rails/test_unit/railtie"

require "dotenv"

# Patch Dotenv to log at debug level so that "[dotenv] Loaded .env" messages aren't seen on startup.
def (Dotenv::Rails.logger).add(_level, ...) = super(Logger::DEBUG, ...)
Dotenv::Rails.load

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

# Load the default Danbooru configuration from config/danbooru_default_config.rb
# and the custom config from config/danbooru_local_config.rb.
begin
  require_relative "danbooru_default_config"
  # Fork: never under test (coordinator #2009). The local config is untracked
  # and differs by box, so a suite that read it tested the code plus one
  # box's file: a clean checkout gated nothing, and the media door's test
  # skipped. Every box now tests the tracked code alone; tests supply values.
  require_relative ENV.fetch("DANBOORU_CONFIG_FILE", "danbooru_local_config") unless Rails.env.test?
rescue LoadError
end

require_relative "../app/logical/danbooru/url"

module Danbooru
  mattr_accessor :config

  # if danbooru_local_config exists then use it as the config, otherwise use danbooru_default_config.
  if defined?(CustomConfiguration)
    self.config = EnvironmentConfiguration.new(CustomConfiguration.new)
  else
    self.config = EnvironmentConfiguration.new(Configuration.new)
  end

  class Application < Rails::Application
    # Use the responders controller from the responders gem
    config.app_generators.scaffold_controller :responders_controller

    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.0
    config.active_record.schema_format = :sql

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks dtext_rb])

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")

    config.autoload_paths += %W[#{config.root}/app/presenters #{config.root}/app/logical/concerns #{config.root}/app/logical #{config.root}/app/mailers]
    config.time_zone = "Eastern Time (US & Canada)"
    config.active_model.i18n_customize_full_message = true

    # Hide sensitive model attributes and request params in exception messages
    # and logs. Symbols are substring matches, so they match any attribute or
    # request param containing the word 'password' etc.
    #
    # https://guides.rubyonrails.org/configuring.html#config-filter-parameters
    #
    # Fork: in every environment, not only production as upstream ships it. A
    # dev box runs on a copy of real accounts, and development logged sign-in
    # passwords in its request log (coordinator #2147).
    config.filter_parameters += [
      :password,               # Login and password change params, and users.bcrypt_password_hash.
      :api_key,                # The `api_key` param used for API authentication.
      :secret,                 # The signed 2FA secret used during 2FA setup, and users.totp_secret.
      :token,                  # The CSRF authenticity token.
      :code,                   # 2FA codes, backup codes, and upgrade codes.
      :credential,             # Site credentials (cookies, tokens, and passwords for source sites).
      :ip_addr,                # IP addresses in params and columns (users.last_ip_addr, user_events.ip_addr, etc).
      :address,                # Email addresses in params and columns (email_addresses.address, etc).
      :email_verification_key, # The token in email verification links.
      :signed_id,              # The token in password reset links.
      :signed_login_event,     # The token in login verification links.
      :email,                  # Fork: email addresses, which signup no longer asks for (emails is retired).
    ]

    # Fork: the one-time password link's token (?reveal=, PasswordReveal) opens
    # a password for whoever holds it, so it is filtered in every environment
    # (a dev box runs on a copy of real accounts): as its own parameter, and
    # inside another one's value, plain or URL-encoded -- the login link's
    # ?url= carries the page's whole address. config/nginx.conf masks the same.
    config.filter_parameters += [:reveal, ->(_key, value) { value.gsub!(/(reveal(?:=|%3D))[^&\s]+/i, "\\1[FILTERED]") if value.is_a?(String) }]

    # Fork: a Login Help request's contact and note (LoginHelpRequest) are
    # never in a log, in any environment. Named by their full key so other
    # notes and contacts are not hidden.
    config.filter_parameters += ["login_help.contact", "login_help.note"]

    raise "Danbooru.config.secret_key_base not configured" if Danbooru.config.secret_key_base.blank?
    config.secret_key_base = Danbooru.config.secret_key_base

    # https://guides.rubyonrails.org/action_mailer_basics.html#intercepting-and-observing-emails
    # app/logical/email_delivery_logger.rb
    config.action_mailer.interceptors = ["EmailDeliveryLogger"]

    # https://guides.rubyonrails.org/configuring.html#config-action-mailer-delivery-job
    # app/jobs/mail_delivery_job.rb
    config.action_mailer.delivery_job = "MailDeliveryJob"

    logger           = ActiveSupport::Logger.new($stderr)
    config.logger    = ActiveSupport::TaggedLogging.new(logger)
    config.log_tags  = [->(_req) { "PID:#{Process.pid}" }]
    config.log_level = Danbooru.config.log_level

    config.action_controller.action_on_unpermitted_parameters = :raise

    # https://guides.rubyonrails.org/configuring.html#config-active-record-async-query-executor
    config.active_record.async_query_executor = :global_thread_pool
    config.active_record.global_executor_concurrency = Danbooru.config.max_concurrency.to_i

    # FORK CHANGE: a release (bin/chanbooru-release) carries its commit in
    # REVISION. The image's DOCKER_IMAGE_REVISION names the commit the IMAGE
    # was built from, which is no longer the code's once a deploy ships code
    # without rebuilding it.
    if Rails.root.join("REVISION").exist?
      config.x.git_hash = Rails.root.join("REVISION").read.strip
    elsif ENV["DOCKER_IMAGE_REVISION"].present?
      config.x.git_hash = ENV["DOCKER_IMAGE_REVISION"]
    elsif system("type git > /dev/null && git rev-parse --show-toplevel > /dev/null")
      config.x.git_hash = `git rev-parse HEAD`.strip
    else
      config.x.git_hash = nil
    end

    # In development mode, allow the site to be embedded in an <iframe> so that it can be viewed inside things like VS Code or Github Codespaces.
    # Who may frame this site. Technetium shows the booru in its main pane when
    # no room is selected (operator, 2026-09-06), so the client's origin is
    # allowed and every other origin is refused -- the same refusal
    # X-Frame-Options: SAMEORIGIN gave, stated as the standard directive that
    # can name a second origin. X-Frame-Options cannot, so it goes; browsers
    # that honour both prefer the CSP anyway. Local environments already
    # dropped the header so the dev client could frame the dev booru.
    #
    # Set on each response, not once into default_headers at boot, because
    # frame_ancestor_origins is a live setting (LiveSettings): a list edited on
    # the box reaches the next response. Outermost, so error pages carry it too.
    config.action_dispatch.default_headers.delete("X-Frame-Options")
    FrameAncestors = Class.new do
      def initialize(app) = @app = app

      def call(env)
        status, headers, body = @app.call(env)
        headers["content-security-policy"] ||= "frame-ancestors 'self' #{Danbooru.config.frame_ancestor_origins.join(" ")}"
        [status, headers, body]
      end
    end
    config.middleware.insert_before 0, FrameAncestors

    # A POST may name another method in `_method` or X-HTTP-Method-Override
    # (Technetium sends its DELETEs that way, as CORS-simple POSTs). A read
    # method is not honoured: turning a POST into a GET or HEAD would route a
    # cross-site form post to a read action, past the forgery check its own
    # POST action runs. The request stays a POST.
    WriteMethodOverride = Class.new(Rack::MethodOverride) do
      def method_override(env)
        method = super
        method unless %w[GET HEAD].include?(method)
      end
    end
    config.middleware.swap Rack::MethodOverride, WriteMethodOverride

    # Disable the origin check to fix `HTTP Origin header didn't match request.base_url` errors when running behind a reverse
    # proxy. This is necessary because some reverse proxies (such as Github Codespaces) set the Origin header incorrectly.
    if ENV["DANBOORU_REVERSE_PROXY"] == "true"
      config.action_controller.forgery_protection_origin_check = false
    end

    canonical_url = Danbooru::URL.parse!(Danbooru.config.canonical_url)
    config.relative_url_root = canonical_url.path.presence

    Rails.application.routes.default_url_options = {
      host: canonical_url.host,
      port: canonical_url.port,
    }
  end

  I18n.enforce_available_locales = false
  Regexp.timeout = 0.1
end
