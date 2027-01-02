# frozen_string_literal: true

require_relative "fourier_live_settings"

# This file contains all the configuration settings for Danbooru.
#
# Don't edit this file. Instead, to configure your Danbooru instance, copy this
# file to config/danbooru_local_config.rb and edit that. Remove all settings you
# don't need to change, and edit only the settings you do need to change.
#
# You can also use environment variables to change settings on the command line.
# For example, to change the site name, you could do:
#
#     DANBOORU_APP_NAME=MyBooru bin/rails server
#
# This works with nearly any setting. Just take the setting name, uppercase it,
# and add DANBOORU_ to the front. More examples:
#
#     DANBOORU_CANONICAL_URL=https://booru.example.com
#     DANBOORU_CONTACT_EMAIL=admin@booru.example.com
#     DANBOORU_DISCORD_SERVER_URL=https://discord.gg/yourbooru
#
# Settings from environment variables will override those from the config file.
#
# You can also set these environment variables in an envfile instead of the
# command line. See the .env file in the root project directory for details.

require_relative "../app/logical/current_user"

module Danbooru
  class Configuration
    # A secret key used to encrypt session cookies, among other things.
    #
    # If this key is changed, existing login sessions will become invalid and
    # all users will be logged out.
    #
    # If this key is stolen, attackers will be able to forge session cookies
    # and login as any user.
    #
    # Must be specified. If this is not specified, then a new secret key will
    # generated every time the server starts, which will log out all users on
    # every restart.
    #
    # Use `rails secret` to generate a random secret key.
    def secret_key_base
      SecureRandom.uuid
    end

    # The name of this Danbooru.
    # Origins allowed to frame this site besides itself (CSP frame-ancestors).
    # Closed by default: the deployment names its client's origins in its
    # local config. The test env names an example origin, so the header test
    # proves a configured origin reaches the header instead of passing over an
    # empty list (coordinator #2009).
    def frame_ancestor_origins
      Rails.env.test? ? ["https://client.example"] : []
    end

    # The landing carousel's "new" row. Upstream behaviour: the newest posts,
    # whatever they are. A fork that scrapes gets to narrow it -- see the local
    # config, and the two-term limit noted there.
    def landing_new_query
      "order:id_desc"
    end

    def landing_new_label
      "Newest Posts"
    end

    def app_name
      if CurrentUser.safe_mode?
        "Safebooru"
      else
        "Danbooru"
      end
    end

    def canonical_app_name
      "Danbooru"
    end

    # A list of alternate domains for your site, if your site is accessible under multiple domains. For example,
    # Danbooru is accessible under danbooru.donmai.us, betabooru.donmai.us, safebooru.donmai.us, etc.
    #
    # Used for converting direct links to these domains to shortlinks, e.g. `https://danbooru.donmai.us/posts/1234` to `post #1234`.
    #
    # Most people should leave this empty.
    def alternate_domains
      []
    end

    # A list of alternate hostnames where safe mode will automatically be enabled.
    def safe_mode_hostnames
      ["safebooru.donmai.us"]
    end

    # The URL for your site, if you have a custom domain name for your site.
    #
    # For example, if your domain name is `booru.example.com`, then you would set this to "http://booru.example.com".
    #
    # If your site supports HTTPS, then set this to `https://`. If you set this to https://, then you must use https://
    # to access your site, because in HTTPS mode session cookies aren't sent for http:// URLs.
    #
    # If your site is accessible under multiple domain names, then this should be the primary URL for your site. For
    # example, Danbooru is available at both https://danbooru.donmai.us and https://betabooru.donmai.us. The canonical
    # URL for Danbooru is https://danbooru.donmai.us because that's the main version of the site.
    #
    # This is used in various places when we need to know the URL of the site, such as when generating emails or when
    # generating links to images.
    #
    # The default is to determine the URL based on the current HTTP request. This means we use the same URL you see in
    # the browser address bar. We fall back to `http:/localhost:3000` in various situations when we're outside of a HTTP
    # request and we can't determine the URL (for example, when generating emails inside background jobs).
    #
    # If you're not running a public site, then you don't need to change this.
    def canonical_url
      CurrentUser.request&.base_url.presence || "http://localhost:#{ENV["DANBOORU_PORT"] || 3000}"
    end

    # The domain name to use for email addresses.
    def email_domain
      Danbooru::URL.parse!(Danbooru.config.canonical_url).host
    end

    # The email address of the admin user. This email will be publicly displayed on the contact page.
    def contact_email
      "webmaster@#{email_domain}"
    end

    # The email address where DMCA complaints should be sent.
    def dmca_email
      "dmca@#{email_domain}"
    end

    # The email address to use for Dmail notifications.
    def notification_email
      "notifications@#{email_domain}"
    end

    # The email address to use for password reset and email verification emails.
    def account_security_email
      "security@#{email_domain}"
    end

    # The email address to use for new user signup emails.
    def welcome_user_email
      "welcome@#{email_domain}"
    end

    # System actions, such as sending automated dmails, will be performed with
    # this account. This account must have Moderator privileges.
    #
    # Run `rake db:seed` to create this account if it doesn't already exist in your install.
    def system_user
      "DanbooruBot"
    end

    # The name of the cookie that stores the current user's login session.
    #
    # Changing this will force all users to login again.
    #
    # Normally the only reason to change this is if you're running multiple Danbooru instances on different subdomains,
    # for example booru.example.com and test.example.com, and you don't want them to share login cookies because they
    # don't share users.
    def session_cookie_name
      "_danbooru2_session"
    end

    # The domain of the cookie that stores the current user's login session.
    #
    # If you're running Danbooru on multiple subdomains, and you want to share cookies across subdomains so that users
    # stay logged in when they visit a different subdomain, then you can set this to the base domain.
    #
    # For example, if you have booru.example.com, beta.example.com, and test.example.com, then you can set this to
    # example.com so that cookies are shared between subdomains and users stay logged in if they switch subdomains.
    #
    # The default is to not share cookies across subdomains. Normally this should not be changed.
    def session_cookie_domain
    end

    # Fork: how long the one-time link from bin/chanbooru-reset-password shows
    # the new password before it stops working (PasswordReveal). Seconds, or a
    # Duration; DANBOORU_PASSWORD_REVEAL_TTL overrides it in seconds.
    def password_reveal_ttl
      24.hours
    end

    # Debug mode does some things to make testing easier. It outputs more verbose logs, it disables parallel testing,
    # and it replaces Danbooru's custom exception page with the default Rails exception page. This is only useful during
    # development and testing.
    #
    # Usage: DANBOORU_DEBUG_MODE=true bin/rails test
    def debug_mode
      false
    end

    # The log level for the application. Valid values are "debug", "info", "warn", "error", or "fatal". "debug" is the
    # most verbose and "fatal" is the least verbose.
    #
    # The default log level is taken from the RAILS_LOG_LEVEL environment variable, otherwise it's "debug" if debug mode
    # is enabled, otherwise it's "error" in production, "info" in development, or "fatal" in testing.
    def log_level
      if ENV["RAILS_LOG_LEVEL"].present?
        ENV["RAILS_LOG_LEVEL"]
      elsif debug_mode
        :debug
      elsif !Rails.env.local?
        :error
      elsif Rails.env.development?
        :info
      else
        :fatal
      end
    end

    # This fork's source, not upstream's (operator, 2026-10-03): the footer's
    # link carries the RUNNING commit, which exists only here.
    def source_code_url
      "https://github.com/fourier-channel/chanbooru"
    end

    def issues_url
      "#{source_code_url}/issues"
    end

    # The maximum number of threads to use for certain operations, such as generating thumbnails or processing bulk
    # update requests.
    #
    # The default is to use 1 thread per CPU core.
    #
    # Set this to 0 to disable multithreading. This may save memory at the cost of reduced performance.
    def max_concurrency
      Concurrent.available_processor_count.to_i.clamp(1..)
    end

    # If true, allow web crawlers such as Google to crawl your site.
    #
    # If false, don't allow crawlers to crawl your site. This means your site won't be indexed by search engines.
    #
    # Setting this to false disallows crawlers in /robots.txt. This will only block crawlers that actually respect
    # robots.txt, mainly search engines, not other bots.
    def allow_web_crawlers?
      true
    end

    # If true, new accounts will require email verification if they seem
    # suspicious (they were created using a proxy, multiple accounts were
    # created by the same IP, etc).
    #
    # This doesn't apply to personal or development installs running on
    # localhost or the local network.
    #
    # Disable this if you're running a public booru and you don't want email
    # verification for new accounts.
    def new_user_verification?
      true
    end

    # FORK POLICY DEFAULTS. Tracked code calls every setting below, and until
    # 2026-10-19 they were defined only in the untracked
    # config/danbooru_local_config.rb, so a clean checkout with an empty local
    # config raised NoMethodError on every request, /up included (found by a
    # fresh-host install rehearsal). The values are the deployment's own, so a
    # new instance starts with the fork's policy; the local config, which
    # carries the reasoning for each, overrides them only where it differs.
    # Each test-environment branch keeps upstream's inherited suite on the
    # upstream rule; the fork's own tests stub the real value.

    # Public signup is closed outside tests; accounts come from signup tokens.
    def enable_signup?
      Rails.env.test?
    end

    # Signup needs an admin-issued signup token (an "invite code").
    def signup_requires_token?
      true
    end

    # Every verified Matrix identity gets a booru account of the same name,
    # made and signed in on its first booru request (MatrixAccount; operator,
    # 2026-11-07). Off under test, where the inherited suite sends identities
    # for other reasons and asserts the anonymous viewer it gets;
    # matrix_account_test stubs it on.
    def matrix_accounts_from_identity?
      !Rails.env.test?
    end

    # The host whose connections may carry X-Fourier-Identity: the reverse
    # proxy that sets it from a verified session (FourierIdentity). nil trusts
    # any peer, which development and the tests use to send it by hand.
    def fourier_identity_proxy
      Rails.env.production? ? "nginx" : nil
    end

    # The creator-data canary's spool (CreatorCanaryAlert): the directory the
    # booru writes each alert into and the host unit that sends as
    # Fourier-chan reads from, with its receipts/ beside. In production the
    # host's directory is bind-mounted here (docker-compose.yaml). Never
    # created by the booru: where it is missing, alerts stay unsent with the
    # reason, and the unsent lamp shows them.
    def creator_canary_spool
      Rails.env.production? ? "/canary-spool" : Rails.root.join("tmp/creator-canary").to_s
    end

    # The host whose connections may ask the md5 question for a Matrix
    # reader (MediaDoorAsk): fourier-auth. nil trusts any peer, which
    # development and the tests use.
    def fourier_media_door
      Rails.env.production? ? "fourier-auth" : nil
    end

    # The first experience a viewer gets: the Modulation skin.
    def default_experience_preset
      Rails.env.test? ? "historical" : "modulation"
    end

    # Who may see deleted posts at all.
    def deleted_post_visibility_level
      Rails.env.test? ? User::Levels::ANONYMOUS : User::Levels::ADMIN
    end

    # Sections this fork does not run, matched against controller_name by
    # FourierRetiredSections, which 404s them for everyone but the owner.
    # Un-retiring `emails` also wakes SessionLoader#login's new-login-location check (a Builder signing in from an
    # unrecognised address is sent an email instead of being signed in), which no account reaches while none can
    # store an address; decide whether it should come back with them.
    def retired_sections
      return [] if Rails.env.test?

      %w[
        comments
        comment_votes
        forum_topics
        forum_posts
        forum_post_votes
        forum_topic_visits
        notes
        note_versions
        media_assets
        ai_tags
        media_metadata
        metrics
        jobs
        emails
        dmcas
      ]
    end

    # What an account on the sessions' board reaches while the forum stays
    # retired for everyone else (operator ruling 2026-10-24, SESSION_COMMS C2
    # in fourier-basis): topics and their posts. Not votes, not visits, not
    # comments or notes. Who is on the board is BoardAccounts.ids, a file on
    # the box.
    def board_sections
      %w[forum_topics forum_posts]
    end

    # Whether the standalone /logout page is retired. DELETE /session, the
    # actual logout, stays open to everyone.
    def logout_page_retired?
      !Rails.env.test?
    end

    # The minimum level that may read /status.
    def status_page_visibility_level
      Rails.env.test? ? User::Levels::ANONYMOUS : User::Levels::ADMIN
    end

    # Video pixel formats accepted beyond upstream's allowlist, each measured
    # (test/functional/fourier_pixel_formats_test.rb says how and when).
    def extra_video_pix_fmts
      Rails.env.test? ? [] : %w[yuv420p10le yuv444p yuv444p10le yuv422p yuv422p10le yuv420p12le yuv422p12le yuv444p12le]
    end

    # The tag the troll jail applies; gated, and it drives a notice on the post.
    def troll_jail_tag
      "troll_jail"
    end

    # An array of regexes containing disallowed usernames.
    def user_name_blacklist
      []
    end

    # An array of regexes containing disallowed words in comments and forum posts.
    def comment_blacklist
      []
    end

    # Large resize image width. Set to nil to disable.
    def large_image_width
      850
    end

    # After a post receives this many comments, new comments will no longer bump the post in comment/index.
    def comment_threshold
      40
    end

    # Maximum size of a direct-file upload in bytes. This doesn't affect files uploaded by URL.
    #
    # If you change this, you must also manually change `client_max_body_size` in your nginx.conf. This must be set with
    # the DANBOORU_MAX_FILE_SIZE environment variable, not in danbooru_local_config.rb, otherwise it won't take effect
    # in `http_content_length_limit` in `config/puma.rb`.
    #
    # Note that Cloudflare's limit is 100MB, so if you're behind Cloudflare it can't be set higher than 100MB.
    def max_file_size
      100.megabytes
    end

    # Maximum resolution (width * height) of an upload. Default: 441 megapixels (21000x21000 pixels).
    def max_image_resolution
      21_000 * 21_000
    end

    # Maximum width of an upload.
    def max_image_width
      40_000
    end

    # Maximum height of an upload.
    def max_image_height
      40_000
    end

    # Maximum duration of a non-admin's video in seconds. Ten minutes outside
    # tests, upstream's 2:20 in them (test/unit/fourier_video_duration_test.rb
    # says what was measured).
    def max_video_duration
      Rails.env.test? ? 140 : 600
    end

    # How long pending posts stay in the modqueue before being deleted.
    def moderation_period
      3.days
    end

    # Upload points can be earned or lost by users. They punish and reward users by adding and removing upload slots.
    # 1000 points is enough for 10 uploads. See app/logical/upload_limit.rb for details on the level system.
    def initial_upload_points
      1000
    end

    # The cap on how many upload points a user can earn.
    def maximum_upload_points
      10_000
    end

    # These slots are added to the ones earned by upload levels and guaranteed to all users, even those at level 0.
    def extra_upload_slots
      5
    end

    # Set mail_delivery_url to configure how emails are sent. The format is "smtp://username:password@example.com:587".
    #
    # If this is not set, then sending emails will be disabled. Emails are used for sending password resets, verifying
    # accounts that sign up from a proxy, and for sending notifications when a user receives a private message (Dmail).
    #
    # If emails aren't being sent, check the /jobs page for errors.
    #
    # For local email testing, you can use MailHog: https://github.com/mailhog/MailHog.
    #
    # https://guides.rubyonrails.org/action_mailer_basics.html#action-mailer-configuration
    # https://guides.rubyonrails.org/configuring.html#configuring-action-mailer
    # https://github.com/mikel/mail/blob/master/lib/mail/network/delivery_methods/smtp.rb
    def mail_delivery_url
      # For Gmail. Replace `username@gmail.com` with your Gmail address.
      # You'll need to enable 2FA and use an app password: https://myaccount.google.com/apppasswords.
      # "smtps://username@gmail.com:password@smtp.gmail.com:587"

      # For Amazon SES. https://docs.aws.amazon.com/ses/latest/dg/send-email-smtp.html
      # "smtps://username:password@email.us-east-1.amazonaws.com"

      # You can set `authentication` to login, plain, or cram_md5 if your server requires LOGIN, PLAIN, or CRAM-MD5 authentication.
      # "smtp://username:password@example.com:587?authentication=login"

      # You can set `enable_starttls` if your server requires STARTTLS.
      # "smtp://username:password@example.com:587?enable_starttls=true&authentication=login"

      # You can set `openssl_verify_mode` to `none` to disable verification of the server's SSL certificate if you have a self-signed certificate.
      # "smtps://username:password@example.com?openssl_verify_mode=none"
    end

    # The path to where uploaded files are stored. You can change this to change where files are
    # stored. By default, files are stored like this:
    #
    # * /original/94/43/944364e77f56183e2ebd75de757488e2.jpg
    # * /sample/94/43/sample-944364e77f56183e2ebd75de757488e2.jpg
    # * /180x180/94/43/944364e77f56183e2ebd75de757488e2.jpg
    #
    # A variant is a thumbnail or other alternate version of an uploaded file; see the Variant class
    # in app/models/media_asset.rb for details.
    #
    # This path is relative to the `base_dir` option in the storage manager (see the `storage_manager` option below).
    def media_asset_file_path(variant)
      md5 = variant.md5
      file_prefix = "sample-" if variant.type == :sample
      "/#{variant.type}/#{md5[0..1]}/#{md5[2..3]}/#{file_prefix}#{md5}.#{variant.file_ext}"

      # To store files in this format: `/original/944364e77f56183e2ebd75de757488e2.jpg`
      # "/#{variant.type}/#{variant.md5}.#{variant.file_ext}"
      #
      # To store files in this format: `/original/iuQRl7d7n.jpg`
      # "/#{variant.type}/#{variant.file_key}.#{variant.file_ext}"
      #
      # To store files in this format: `/original/12345.jpg`
      # "/#{variant.type}/#{variant.id}.#{variant.file_ext}"
    end

    # The URL where uploaded files are served from. You can change this to customize how images are
    # served. By default, files are served from the same location where they're stored.
    #
    # `custom_filename` is an optional tag string that may be included in the URL. It requires Nginx
    # rewrites to work (see below), so it's ignored by default.
    #
    # The URL is relative to the `base_url` option in the storage manager (see the `storage_manager` option below).
    #
    # Fork: THE MEDIA DOOR. Deployed, media the booru does not hold is served
    # from R2 through the fourier-auth gate, two kinds by two routes, because
    # they are authorised differently:
    #
    #   mxc://...  -> the homeserver's own media URL   room membership
    #   everything -> <gate>/booru/<md5>.<ext>         the fourier session
    #
    # A Matrix post goes to the CANONICAL Matrix media URL, the one every
    # client requests, byte for byte (operator ruling 2026-08-15: "the entire
    # site is supposed to be multiple surfaces into the same exact data"): the
    # booru shows the image if and only if the viewer is in the room it was
    # posted to. When every copy at the post's source is gone, the link names
    # a live alias of it in a room the viewer is in instead
    # (PostMxc.served_mxc), and the door asks the same question of that one.
    # An <img> cannot send a Bearer token, so the browser presents
    # the fourier_session cookie, which rides along on the same site. Any other
    # post has no room to ask about, so the gate's booru route serves it on the
    # fourier session; its object is in R2 under media/<md5>.<ext>
    # (StorageManager::FourierR2).
    #
    # Tracked since coordinator #2009; it lived in the untracked local config,
    # out of every gate's reach. WHERE the door and the homeserver are is the
    # deployment's (fourier_gate_path, fourier_media_origin), never written in
    # this public repo; a deployment without them refuses, naming the fix.
    # Development and test have neither, but they have the image volume, so
    # upstream's path, at the end, serves them.
    def media_asset_file_url(variant, custom_filename)
      unless Rails.env.local?
        # Danbooru variant type -> the thumbnail size asked for. original and
        # full are absent on purpose: they get the full-size download.
        size = { "180x180": [180, 180], "360x360": [360, 360], "720x720": [720, 720], "sample": [850, 850] }[variant.type]
        mxc = %r{\Amxc://(?<server>[A-Za-z0-9.:-]+)/(?<id>[A-Za-z0-9_-]+)\z}.match(variant.media_asset.post&.then { |post| PostMxc.served_mxc(post) }.to_s)
        if mxc
          origin = Danbooru.config.fourier_media_origin.presence or raise "fourier_media_origin is not set, so a Matrix post's image has no door. fix: define fourier_media_origin in config/danbooru_local_config.rb (canon: fourier-basis ops/hetzner/danbooru), then recreate the booru's containers."
          base = "#{origin}/_matrix/client/v1/media"
          return size ? "#{base}/thumbnail/#{mxc[:server]}/#{mxc[:id]}?width=#{size[0]}&height=#{size[1]}&method=scale" : "#{base}/download/#{mxc[:server]}/#{mxc[:id]}"
        end

        asset = variant.media_asset
        if asset.md5.present? && asset.file_ext.present?
          gate = Danbooru.config.fourier_gate_path.presence or raise "fourier_gate_path is not set, so a post's image has no door. fix: define fourier_gate_path in config/danbooru_local_config.rb (canon: fourier-basis ops/hetzner/danbooru), then recreate the booru's containers."
          # The same ?w=/?h= shape as the Matrix route; the gate snaps it to a
          # rendition fourier-sampling actually uploaded.
          return size ? "#{gate}/booru/#{asset.md5}.#{asset.file_ext}?w=#{size[0]}&h=#{size[1]}" : "#{gate}/booru/#{asset.md5}.#{asset.file_ext}"
        end
      end

      media_asset_file_path(variant)

      # To serve files in this format:
      #
      #     /original/d3/4e/__kousaka_tamaki_to_heart_2_drawn_by_kyogoku_shin__d34e4cf0a437a5d65f8e82b7bcd02606.jpg.
      #
      # Uncomment the code below and add the following to Nginx:
      #
      #     # Strip tags from filenames (/original/d3/4e/__kousaka_tamaki_to_heart_2_drawn_by_kyogoku_shin__d34e4cf0a437a5d65f8e82b7bcd02606.jpg => /original/d3/4e/d34e4cf0a437a5d65f8e82b7bcd02606.jpg)
      #     location ~ ^(.*)/__[^/]+?__([^/]+)$ {
      #       rewrite ^(.*)/__[^/]+?__([^/]+)$ $1/$2;
      #     }
      #
      # custom_filename = "__#{custom_filename}__" if custom_filename.present?
      # file_prefix = "sample-" if variant.type == :sample
      # "/#{variant.type}/#{variant.md5[0..1]}/#{variant.md5[2..3]}/#{custom_filename}#{file_prefix}#{variant.md5}.#{variant.file_ext}"
    end

    # The location where images should be stored. By default, images are stored under `public/data`.
    def image_storage_path
      Rails.root.join("public/data")
    end

    # The method to use for storing uploaded files.
    #
    # Fork: deployed, R2 (StorageManager::FourierR2), named by R2_BUCKET, which
    # has no default on purpose: a wrong-but-plausible fallback would write
    # media into whichever bucket happened to be named, and the name is the
    # deployment's, not this public repo's. Development and test have no R2
    # credentials and no reason to want them; the dev stack's image volume and
    # upstream's local store serve them.
    def storage_manager
      unless Rails.env.local?
        bucket = ENV["R2_BUCKET"].presence or raise "R2_BUCKET is not set, so the booru has nowhere to store media. fix: set R2_BUCKET in the booru's environment (.env.local), then recreate its containers."
        return @storage_manager ||= StorageManager::FourierR2.new(bucket: bucket, base_url: "#{Danbooru.config.canonical_url}/data")
      end

      # Store files on the local filesystem.
      # base_dir - where to store files (default: under public/data)
      # base_url - where to serve files from (default: #{canonical_url}/data)
      StorageManager::Local.new(base_url: "#{Danbooru.config.canonical_url}/data", base_dir: Danbooru.config.image_storage_path)
    end

    # The method to use for backing up image files.
    def backup_storage_manager
      # Don't perform any backups.
      StorageManager::Null.new

      # Backup files to /mnt/backup on the local filesystem.
      # StorageManager::Local.new(base_dir: "/mnt/backup")
    end

    # A short description of your site that goes in the <meta name="description"> tag. Used by search engines.
    #
    # https://developers.google.com/search/docs/crawling-indexing/special-tags#meta-tags
    # https://developers.google.com/search/docs/appearance/snippet
    def site_description
    end

    # A short tagline for your site that goes in the page title on the front page. Used by search engines.
    def site_tagline
    end

    # Any custom code you want to insert into the default layout without
    # having to modify the templates.
    def custom_html_header_content
      nil
    end

    # The HTML that should go on the contact page.
    def contact_page_html
    end

    # The number of posts displayed per page.
    def posts_per_page
      20
    end

    # THE BROWSING TIER (ACCOUNT_LIMITS.md 2.7). Defaults here so a clean
    # checkout answers them; config/danbooru_local_config.rb, which carries the
    # reasoning, overrides them only where it differs. Read only in user.rb
    # (User#can_browse_freely?, #listing_page_limit, #listing_per_page_limit).
    #
    # A viewer at or above this level browses without restriction.
    def full_browsing_level
      User::Levels::MEMBER
    end

    # How many records a viewer below full browsing sees per page of any list.
    def restricted_browsing_per_page
      20
    end

    # The level a newly created account starts at. Member: it browses freely,
    # in safe mode until it is age-checked (Developer, 2026-12-12,
    # q-member-start-safe-mode; User#age_check_pending). A signup that
    # verification flags is Restricted whatever this says (UserSignup).
    def default_user_level
      User::Levels::MEMBER
    end

    # The posting pipeline's buckets: fourier-sampling and the bridge post as
    # Builder-and-above accounts, and these are the ceilings the operator tunes
    # (PostPolicy, UploadPolicy, ArtistCommentaryPolicy say why each is what it
    # is). Live in production (LiveSettings); a rebuild moved them twice before.
    def importer_posts_create_rate_limit
      { per_minute: 120.0, burst: 120 }
    end

    def importer_uploads_create_rate_limit
      { per_minute: 96.0, burst: 120 }
    end

    def importer_artist_commentaries_write_rate_limit
      { per_minute: 120.0, burst: 120 }
    end

    # Tags that are not visible in safe mode.
    def safe_mode_restricted_tags
      []
    end

    # If a new user uploads a post with any of these AI tags, the post will be blocked.
    def new_uploader_blocked_ai_tags
      # "tag1,>50% or tag2,>75% or tag3,>90%"
      nil
    end

    # GATED TAGS. A post carrying one exists only for viewers with the
    # sees_restricted_posts account flag (Post#hidden_as_gated?); for everyone
    # else the post, its image and the tag names are not there at all.
    #
    # HERE, not only in the untracked danbooru_local_config.rb: a checkout
    # without that file gated nothing, so the cloud gate runner drew a gated
    # post to a signed-out visitor (coordinator #2007). A rule that withholds
    # content fails closed, so it ships with the code. A local config may add
    # to this list and never drop from it (test/functional/gated_posts_test.rb).
    #
    # NOTE: %w[] takes NO comments; a comment inside the literal becomes data.
    # A tag that does not exist yet is inert -- the match is against
    # tag_string -- so listing ones the tagger has not emitted yet costs nothing.
    def restricted_tags
      %w[
        loli
        shota
        toddlercon
        child
        toddler
        baby
        infant
        young
        aged_down
        age_regression
      ]
    end

    # Tag searches with less than this many results will be considered "small
    # searches" and optimized specially. This is unnecessary unless you have a
    # Danbooru-sized database.
    def small_search_threshold
      nil
    end

    # Your Pixiv PHPSESSID cookie. Get this by logging in to Pixiv and using
    # the devtools to find the PHPSESSID cookie. This is need for Pixiv upload
    # support.
    def pixiv_phpsessid
      nil
    end

    # Your Newgrounds "ng_remember" cookie. Login to Newgrounds then use the
    # devtools to find the "ng_remember" cookie.
    def newgrounds_ng_remember_cookie
      nil
    end

    # Your NicoSeiga "user_session" cookie. Login to NicoSeiga then use the
    # devtools to find the "user_session" cookie.
    def nico_seiga_user_session
      nil
    end

    def nijie_login
      nil
    end

    def nijie_password
      nil
    end

    # Register at https://www.deviantart.com/developers/
    def deviantart_client_id
      nil
    end

    def deviantart_client_secret
      nil
    end

    # Your DeviantArt `auth` cookie.
    def deviantart_auth_cookie
      nil
    end

    # Your DeviantArt `auth_secure` cookie.
    def deviantart_auth_secure_cookie
      nil
    end

    # Your DeviantArt `userinfo` cookie.
    def deviantart_userinfo_cookie
      nil
    end

    # http://tinysubversions.com/notes/mastodon-bot/
    def pawoo_access_token
      nil
    end

    # Your Tinami "Tinami2SESSID" cookie. Login to Tinami then use the devtools to find the "Tinami2SESSID" cookie.
    def tinami_session_id
      nil
    end

    # 1. Register app at https://www.tumblr.com/oauth/register.
    # 2. Copy "OAuth Consumer Key" from https://www.tumblr.com/oauth/apps.
    def tumblr_consumer_key
      nil
    end

    # Your Fantia "_session_id" cookie. Login to Fantia then use the
    # devtools to find the "_session_id" cookie.
    def fantia_session_id
    end

    # Your Furaffinity "a" cookie. Login to Furaffinity then use the
    # devtools to find the "a" cookie.
    # !!WARNING!! logging out of furaffinity will expire this cookie too!
    def furaffinity_cookie_a
    end

    # Your Furaffinity "b" cookie. Login to Furaffinity then use the
    # devtools to find the "b" cookie.
    def furaffinity_cookie_b
    end

    # Your ArtStreet (medibang.com) "MSID" cookie. Needed to view R-18 works.
    #
    # After you create an account, go to https://medibang.com/myProfile/myProfileModifyForm/ to set your age to 18+,
    # then enable mature content. After you login, use the devtools to find the "MSID" cookie.
    def art_street_session_cookie
    end

    # Your Twitter "auth_token" cookie. A 40-character hex string.
    #
    # Login to Twitter, open the devtools, open a tweet, then use the devtools to find the /TweetDetail request and look for the auth_token cookie.
    def twitter_auth_token
    end

    # Your Twitter "ct0" cookie. Also available in the X-CSRF-Token HTTP Header. A 160-character hex string.
    #
    # Login to Twitter, open the devtools, open a tweet, then use the devtools to find the /TweetDetail request and look for the ct0 cookie or the x-csrf-request header.
    def twitter_csrf_token
    end

    # Your Xfolio "xfolio_session" cookie. Login to Xfolio then use the
    # devtools to find the "xfolio_session" cookie.
    def xfolio_session
    end

    # Your Ci-En "ci_en_session" cookie. Login to Ci-En then use the
    # devtools to find the "ci_en_session" cookie.
    def ci_en_session_cookie
    end

    # Your Poipiku "POIPIKU_LK" cookie. Login to Poipiku then use the
    # devtools to find the "POIPIKU_LK" cookie.
    def poipiku_session_cookie
    end

    # Your Zerochan user ID. Login to Zerochan then use the devtools to find the "z_id" cookie.
    def zerochan_user_id
    end

    # Your Zerochan "z_hash" cookie. Login to Zerochan then use the devtools to find the "z_hash" cookie.
    def zerochan_session_cookie
    end

    # Your Inkbunny username and password. After creating your account, go to https://inkbunny.net/account.php and
    # enable the "Enable API access" option, then go to https://inkbunny.net/userrate.php and enable all ratings to see
    # all content.
    def inkbunny_username
    end

    def inkbunny_password
    end

    # Your Postype "PSE3" cookie. Login to Postype then use the devtools to find the "PSE3" cookie.
    # After creating your account, go to https://www.postype.com/account/settings and enable the "Viewing adult content
    # by foreigners" setting to see all content.
    def postype_session_cookie
    end

    # Your Behance "iat0" cookie. Login to Behance then use the devtools to find the "iat0" cookie.
    def behance_session_cookie
    end

    # Your Piapro.jp "piapro_s" cookie. Login to Piapro then use the devtools to find the "piapro_s" cookie.
    def piapro_session_cookie
    end

    # Your Plurk "plurktokena" cookie. Login to Plurk then use the devtools to find the "plurktokena" cookie.
    def plurk_session_cookie
    end

    # Your Reddit "reddit_session" cookie
    def reddit_session_cookie
    end

    # Your Xiaohongshu site host. Can be either "www.xiaohongshu.com" or "www.rednote.com".
    def xiaohongshu_api_host
    end

    # Your Xiaohongshu "gid" cookie. Login to Xiaohongshu then use the devtools to find the "gid" cookie.
    def xiaohongshu_session_cookie
    end

    # Your Xiaohongshu "webId" cookie
    def xiaohongshu_webid_cookie
    end

    # Your Xiaohongshu "webId" cookie
    def xiaohongshu_web_session_cookie
    end

    # Your Huashijie "userId" cookie.
    def huashijie_user_id
    end

    # Your Huashijie "token" cookie.
    def huashijie_session_cookie
    end

    # Your Gelbooru user ID.
    def gelbooru_user_id
    end

    # Your Gelbooru API key. Found at https://gelbooru.com/index.php?page=account&s=options
    def gelbooru_api_key
    end

    # Your Rule34.xxx user ID.
    def rule34_xxx_user_id
    end

    # Your Rule34.xxx API key. Found at https://rule34.xxx/index.php?page=account&s=options
    def rule34_xxx_api_key
    end

    # Your Google Blogger API key. Go to https://developers.google.com/blogger/docs/3.0/using#APIKey to create an API key.
    # You can also use gallery-dl's API key, but you might get rate-limited if others are using it.
    # https://github.com/mikf/gallery-dl/blob/07d962d60aed598f0ee8578df914c38e5fc939aa/gallery_dl/extractor/blogger.py#L162
    def blogger_api_key
    end

    # A list of tags that should be removed when a post is replaced. Regexes allowed.
    def post_replacement_tag_removals
      %w[replaceme .*_sample resized upscaled downscaled md5_mismatch
         jpeg_artifacts corrupted_image missing_image missing_sample missing_thumbnail
         resolution_mismatch source_larger source_smaller source_request non-web_source]
    end

    # Posts with these tags will be highlighted in the modqueue.
    def modqueue_warning_tags
      %w[ai-generated ai-assisted anime_screenshot game_screenshot bad_source duplicate
         hard-translated image_sample md5_mismatch nude_filter off-topic paid_reward resized
         third-party_edit]
    end

    # Whether the Gold account upgrade page should be enabled.
    def user_upgrades_enabled?
      false
    end

    # Whether to enable API rate limits.
    def rate_limits_enabled?
      true
    end

    # How often the landing carousel's multi-creator rows are re-searched, in
    # the background. Read by config/initializers/clockwork.rb (the schedule)
    # and by LandingShowcaseCache (the stale check), so the two cannot drift.
    # Lives HERE and not as a constant on the cache class because an
    # initializer cannot reference an autoloaded app class at boot -- doing so
    # raised NameError and stopped the app starting, which is the one failure a
    # front-page setting must never be able to cause.
    #
    # Operator, 2026-09-19: "Hourly is far too long. It should be every 5
    # minutes or so. That's a max of 30 individual tag searches every 5
    # minutes -- very little load on the box."
    def landing_refresh_every
      5.minutes
    end

    # Where the landing carousel's Blog row reads the blog's posts: the index
    # fourier-domain's tools/render-docs.py publishes beside the blog itself.
    # The booru is one more reader of that file, on the same refresh clock as
    # the creator rows (LandingBlogCache). Links and pictures in the index are
    # root-relative and are resolved against THIS address, so the row's links
    # point wherever the index came from. A string, so DANBOORU_LANDING_BLOG_INDEX_URL
    # overrides it safely (a dev stack points it at a local copy of the site).
    def landing_blog_index_url
      "https://41chan.net/blog/index.json"
    end

    # How recently a creator must have posted to be "active" -- the lamp on an
    # artist pill (operator, 2026-09-19: "lit up green when that creator is
    # 'active' -- i.e. has within the past 5 minutes made a post directly to
    # the booru, or had a post attributed to them via sample or tunnel").
    # A duration; CreatorActivity reads it, the post page polls at a fraction
    # of it.
    def creator_active_window
      5.minutes
    end

    # Whether a post carrying a banished tag or the jail tag is withheld from
    # everyone but the pipeline (operator ruling 2026-09-24: such a post "is
    # supposed to immediately disappear from the booru view surface"; and
    # 2026-10-12: the booru never shows banished tags, ever -- no admin
    # reveal). See TagBanishment.withholds_posts_from?.
    #
    # HERE, not in danbooru_local_config.rb where the fork's other
    # restrictions sit: that file has been untracked since 2026-09-11 (its
    # canon is the deployment's own copy), so a switch the code cannot run
    # without has to ship with the code, or the first deploy that lacks the
    # local line raises on every admin search.
    #
    # FALSE under test, the fork restriction pattern: this adds negated terms
    # to every admin search, and the inherited suite asserts admin searches as
    # upstream shapes them. banished_post_visibility_test stubs it true and
    # asserts every door.
    def banished_posts_withheld?
      !Rails.env.test?
    end

    # Whether an error response carries its backtrace for everyone, rather
    # than for admins only. Upstream sends it to anyone: the JSON error body's
    # "backtrace" and the error page's file:line list. Here that named the
    # line that raised, so a hidden post (posts_controller.rb:50) and a
    # missing one (the find) answered differently -- an existence oracle for
    # every jailed post (leak audit 2026-10-01) -- and it publishes the code's
    # layout to whoever asks.
    #
    # TRUE outside production: a dev box wants its traces, and the inherited
    # suite renders errors as upstream does. hidden_post_doors_test stubs it
    # false and asserts the production shape.
    def error_backtraces_public?
      !Rails.env.production?
    end

    # A media asset with no post has not been published, so it is not public:
    # only an admin and the account that uploaded it see it (fork rule,
    # 2026-09-30). Upstream shows an unposted asset to everyone
    # (MediaAssetPolicy#can_see_image?: post.blank? || post.visible?), and here
    # every image fourier-sampling ingests is uploaded BEFORE the taggers and
    # the troll jail judge it -- so /media_assets.json handed anyone the md5 and
    # variant URLs of ~163,000 unposted images, jailed ones included, and the
    # media gate serves bytes by md5 to anyone (imageboard media is gated by
    # the booru's own visibility, ruling 2026-09-18). Measured: the 180x180
    # variant of jailed image 5b67da1e... fetched with no session. Off under
    # test (the fork restriction pattern); unposted_media_asset_visibility_test
    # stubs it on and asserts every door.
    def unposted_media_assets_restricted?
      !Rails.env.test?
    end

    # Whether /media_assets and /ai_tags, and the pages and searches behind
    # them, answer an admin only (coordinator #2935, boo.83). Those indexes list
    # every image the booru holds, posted or not, and nobody but an admin has a
    # use for them. The deployment's retired_sections list already 404s both
    # for all but the Owner; this is the wall behind it, so dropping a name from
    # that list does not reopen them. Off under test (the fork restriction
    # pattern); fourier_retired_sections_test stubs it on.
    def media_asset_indexes_admin_only?
      !Rails.env.test?
    end

    # Whether every listing that names posts is for members only (operator
    # ruling 2026-10-07: "An anonymous viewer is not supposed to be paging
    # through all of the content 20 posts at a time."). The browsing cap held
    # /posts to one page, but /explore/posts/popular walked every date at any
    # page size, and /artist_commentaries, /post_approvals and the rest of the
    # post-adjacent indexes paged on with previews. MembersOnly.post_listing!
    # reads this; see there for every door it shuts and why.
    #
    # Off under test (the fork restriction pattern): the inherited suite lists
    # these indexes signed out and asserts upstream's answer.
    # members_only_post_listings_test stubs it on and asserts every door.
    def post_listings_members_only?
      !Rails.env.test?
    end

    # DEFAULT-DENY for a signed-out viewer (operator, 2026-10-07: "I'm trying
    # to solidify the view surfaces and keep finding new ways for danbooru to
    # show every single post to whoever bothered to ask."). With this on, a
    # viewer with no booru session, no API key and no verified Matrix identity
    # is refused EVERY controller action except the ones on
    # MembersOnly::ANONYMOUS_DOORS, one list with a reason per entry. A route
    # added later is therefore closed until someone opens it on purpose. A
    # signed-in viewer is untouched. See MembersOnly for the list and the rule.
    #
    # Off under test (the fork restriction pattern): the inherited suite asks
    # hundreds of pages signed out and asserts upstream's answer.
    # anonymous_default_deny_test stubs it on and walks the whole routes table.
    def anonymous_default_deny?
      !Rails.env.test?
    end

    # The booru accounts that post ON SOMEONE ELSE'S BEHALF, by the names they
    # have on production (read 2026-09-29): `sample`, fourier-sampling's, and
    # `tunnel`, fourier-tunnel's. Matched on the account name,
    # case-insensitively. Read by FourierCreatorPrivacy: a post has a creator,
    # who alone sees its private creator tags and generation data (operator
    # ruling 2026-09-29), and when no creator was recorded for a post its
    # uploader is the creator -- unless the uploader is one of these. A
    # posting bot is never anybody's creator, so a bot-uploaded post with no
    # recorded creator has private data NOBODY sees.
    #
    # A NAME, SO A RENAME TURNS A BOT INTO A PERSON. The tunnel's account was
    # `bridge` until 2026-08-13, and `bmb` names the tunnel's repo and
    # container, never its booru login. A list naming either would make the
    # real `tunnel` account the "creator" of every post it uploaded with no
    # recorded creator (round-two finding 4). Rename a bot and change this in
    # the same breath; script/fourier_backfill_post_creators.rb warns about a
    # name here that matches no account.
    #
    # HERE and not in danbooru_local_config.rb for the reason
    # banished_posts_withheld? gives: that file is untracked, and the code
    # cannot run without this. A deployment whose bots are named otherwise
    # overrides it there.
    #
    # The SAME list under test: the user factory's names are random, so no
    # upstream test posts as either, and the fork's tests create accounts
    # named `tunnel` and `sample` to ask the real list rather than a stub.
    #
    # ALSO THE LIST OF WHO MAY POST AT ALL (operator ruling 2026-10-07: "The
    # upload path is only ever used by the bots. Normal users are not
    # intended to be able to post directly."). One fact, the posting bots,
    # read by PostingAccounts for every door that makes content from a file
    # or a URL. Empty or missing means NOBODY may post: the refusal names
    # this setting.
    def fourier_posting_bot_names
      %w[sample tunnel]
    end

    # Whether only the posting bots (fourier_posting_bot_names) may upload,
    # post or replace a file. Off under test (the fork restriction pattern):
    # the inherited suite uploads and posts as factory accounts with random
    # names. posting_accounts_test stubs it on and asserts every door.
    def posting_restricted_to_bots?
      !Rails.env.test?
    end

    # The booru accounts that are the jail panel: the only callers of POST
    # /fourier_jail/release and the only readers of its GET feed of the
    # booru's own jailings. Operator ruling 2026-10-09: release happens only
    # from the jail panel, by the jail account -- any other approver who held
    # a jailed md5 could otherwise release it outside the panel, with
    # sampling's record still holding it jailed. fourier-sampling's posting
    # account; not derived from fourier_posting_bot_names, because the tunnel
    # posts and never releases. HERE rather than in the untracked
    # danbooru_local_config.rb, for the reason banished_posts_withheld?
    # gives. Empty means nobody, and the refusal names this setting.
    def fourier_jail_release_names
      %w[sample]
    end

    # The booru accounts that may read the QUARANTINE DOCUMENT (GET
    # /fourier_jail/release.json?quarantine=1): every post carrying a flagged
    # or banished tag or the jail tag, by id, md5 and mxc (FLAGGED-TAG
    # QUARANTINE, operator rulings 2026-10-12). `sample` (fourier-sampling:
    # withholds them from its published pages, reads the banished list for
    # its auto-jail and its unbanish), `tunnel` (fourier-tunnel: stops
    # writing the names into Matrix room tag state) and `gate` (fourier-auth:
    # refuses them at the Matrix media door and on publication grants; its
    # api key is scoped to fourier_jail:index, with no IP list -- ApiKey
    # refuses private addresses, and fourier-auth calls over the docker
    # bridge). A NAME IS NOT ENOUGH: each reader must also be above Member,
    # so whoever registers one of these names first reads nothing -- an
    # admin promotes the real account (Tester or above), and the refusal says
    # so. Only the pipeline (TagBanishment.pipeline?) is given the NAMES;
    # `gate` gets posts alone. HERE rather than
    # in the untracked danbooru_local_config.rb, for the reason
    # banished_posts_withheld? gives. Empty means nobody, and the refusal
    # names this setting.
    def fourier_quarantine_reader_names
      %w[sample tunnel gate]
    end

    # The Matrix homeserver whose users fourier-tunnel mints `41chan_<localpart>`
    # poster tags for. The creator backfill proposes @<localpart>:<this> for a
    # post's poster tag; a remote @alice:elsewhere is not 41chan_alice.
    def fourier_matrix_server_name
      "41chan.net"
    end

    # Where a person changes their Matrix password: MAS's own account page.
    # The page a password reset shows (password_resets/revealed) links it
    # beside a Matrix password set from bin/chanbooru-reset-password --matrix.
    def fourier_matrix_account_url
      "https://auth.41chan.net/account/"
    end

    # Where the owner's Sample nav pill goes: fourier-sampling's curation
    # surface, on its own host (operator ruling 2026-10-09: it moves from
    # booru.41chan.net/sample to sample.41chan.net, and the old links are
    # retired, not redirected). ABSOLUTE because it is another origin; read by
    # both navbars so the address is written once.
    #
    # The pill is a plain same-frame link, no target (ruling 2026-10-09: "be
    # absolutely sure that calling sample from within the booru from within
    # sample doesn't cause a cascade"). Inside Technetium the booru is a frame;
    # following this link repaints THAT frame, and sample's way-back link to
    # the booru repaints it again, so going back and forth never nests a frame.
    #
    # Who may use the surface is decided THERE, by the viewer's Matrix power
    # level in the moderators' room (ruling 2026-10-09), not by the booru --
    # this setting only says where it is.
    def fourier_sample_url
      "https://sample.41chan.net/"
    end

    # The shared secret a sign-up provider signs creator-group membership
    # changes with (POST /webhooks/receive?source=creator_membership, design
    # CREATOR_VISIBILITY Q5: "the signed endpoint for a payment provider is
    # built alongside, unused"). Blank leaves the endpoint answering 503.
    # Entered in .env.local / the local config, never committed.
    def creator_membership_webhook_secret
    end

    # GATE 3 FOR POSTS (fourier-basis docs/design/GATE3_MATRIX_POSTS.md,
    # operator rulings 2026-10-14/15): whether a Matrix post -- one with at
    # least one mxc -- is shown only to the viewers its image is shown to
    # (posts.room_ids against the viewer's rooms, MatrixViewerRooms). OFF
    # until the placements feed has covered every mxc:// post and the
    # operator has said to turn it on: it changes what everyone sees. The
    # record (matrix_media, post_mxcs, posts.room_ids) is kept whatever this
    # says. HERE rather than in the untracked danbooru_local_config.rb, for
    # the reason banished_posts_withheld? gives. Tests stub it on.
    def gate3_matrix_posts_enforced?
      false
    end

    # fourier-auth on the booru's Docker network (it is not on the tailnet):
    # MatrixViewerRooms asks GET <this>/verify?gate=rooms with the viewer's
    # own fourier_session cookie for the rooms that viewer is joined to.
    def fourier_auth_internal_url
      "http://fourier-auth:8010"
    end

    # fourier-auth's internal Login Help door on the booru's Docker network:
    # LoginHelp POSTs <this>/login, every op (aids, issue, standing), with the
    # shared secret in X-Fourier-Login-Help. It answers only calls that carry
    # that header.
    def fourier_auth_login_help_url
      "http://fourier-auth:8012"
    end

    # LOGIN HELP (LoginHelp, LoginHelpRequest): the secret the booru sends
    # fourier-auth in X-Fourier-Login-Help, the same value as fourier-auth's
    # LOGIN_HELP_SECRET (declared in fourier-secrets). A secret: set
    # DANBOORU_FOURIER_LOGIN_HELP_SECRET in the gitignored .env.local, never
    # here. nil: the form still takes requests, and the review page says the
    # calls to fourier-auth are off and how to switch them on.
    def fourier_login_help_secret
      nil
    end

    # One line on the Login Help form naming a password vault. Empty until
    # one is chosen (Developer, board #538): the form's advice stays generic.
    def fourier_login_help_vault_line
      nil
    end

    # fourier-tunnel's internal server on the booru's Docker network (alias
    # fourier-tunnel, port 8011; it is not published on the host).
    # MatrixVisibilityPush POSTs /visibility/<post id> here when a post placed
    # in Matrix rooms is jailed, deleted or gated, so its rooms hear it at once.
    def fourier_tunnel_internal_url
      "http://fourier-tunnel:8011"
    end

    # The same-origin path the reverse proxy sends to the fourier-auth gate,
    # e.g. "/gate": the media door (#media_asset_file_url) serves every image
    # that is not a Matrix post through it. The deployment's value, set in
    # its local config. nil: a deployed booru refuses to draw such an image,
    # naming this setting.
    def fourier_gate_path
      nil
    end

    # The public origin Matrix media and profiles are read through (the
    # homeserver's client API behind fourier-auth), e.g.
    # "https://matrix.example.net". The media door sends a Matrix post's image
    # here, and the creator gallery reads its creator's Matrix avatar and name
    # from here (CreatorGalleryLayout#avatar). nil: not set; a deployed booru
    # refuses to draw a Matrix post's image, and the gallery draws a monogram
    # and tells its owner to set it.
    def fourier_media_origin
      nil
    end

    # An access token of an account on that homeserver, used only to read
    # Matrix profiles: the homeserver answers them to signed-in accounts alone
    # (require_auth_for_profile_requests). A secret: set
    # DANBOORU_FOURIER_MATRIX_PROFILE_TOKEN in the gitignored .env.local, never
    # here. nil: the gallery draws a monogram and tells its owner to set it.
    def fourier_matrix_profile_token
      nil
    end

    # TIMED LINKS (CreatorTimedLinks; fourier-basis docs/design/CREATOR_REACH.md
    # sec 2): fourier-sampling's publications service as the booru reaches it,
    # through Caddy's :5181 door on the danbooru_default bridge gateway -- the
    # door fourier-auth reads published pages through. Set
    # DANBOORU_FOURIER_SAMPLING_INTERNAL_URL in .env.local (the gateway address
    # is the box's, so it is not written here). nil: the gallery editor says
    # timed links are not switched on.
    def fourier_sampling_internal_url
      nil
    end

    # The key the booru asks sampling for creator links with; the same value as
    # FS_CREATOR_LINK_KEY in /etc/fourier-sampling/env. A secret: set
    # DANBOORU_FOURIER_SAMPLING_CREATOR_KEY in the gitignored .env.local, never
    # here.
    def fourier_sampling_creator_key
      nil
    end

    # Whether to enable comments.
    def comments_enabled?
      true
    end

    # Whether to enable the forum.
    def forum_enabled?
      true
    end

    # Whether to enable autocomplete.
    def autocomplete_enabled?
      true
    end

    # If defined, Danbooru will automatically post new forum posts to the
    # Discord channel belonging to this webhook.
    def discord_webhook_id
    end

    def discord_webhook_secret
    end

    # Settings used for Discord slash commands.
    #
    # * Go to https://discord.com/developers/applications
    # * Create an application.
    # * Copy the client ID and public key.
    # * Create a bot user.
    # * Copy the bot token.
    # * Go to the OAuth2 page, select the `bot` and `applications.commands`
    #   scopes, and the `Administrator` permission, then follow the oauth2
    #   link to add the bot to the Discord server.
    def discord_application_client_id
    end

    def discord_application_public_key
    end

    def discord_bot_token
    end

    # The ID of the Discord server to register slash commands for.
    def discord_guild_id
    end

    # A secret key used to sign unsubscribe links in emails. If this key is
    # changed, unsubscribe links in old emails will stop working. By default
    # it's derived from `secret_key_base`.
    def email_key
      Rails.application.key_generator.generate_key("email_key")
    end

    # The url of the Discord server associated with this site.
    def discord_server_url
      nil
    end

    # The twitter username associated with this site (username only, don't include the @-sign).
    def twitter_username
      nil
    end

    def twitter_url
      return nil unless Danbooru.config.twitter_username.present?
      "https://twitter.com/#{Danbooru.config.twitter_username}"
    end

    # The proxy to use for outgoing HTTP requests.
    #
    # If you use a proxy and you're running a public-facing site, you should be careful to configure the proxy to block
    # HTTP requests to the local network. That is, block requests to e.g. 127.0.0.1 and 192.168.0.1/24 so that users
    # can't upload URLs like `http://192.168.0.1.nip.io/` to trigger HTTP requests to servers inside your local network.
    def http_proxy
      # "http://username:password@proxy.example.com:1080"
    end

    # The URL for the Reportbooru server (https://github.com/evazion/reportbooru).
    # Optional. Used for tracking post views, popular searches, and missed searches.
    # Set to http://localhost/mock/reportbooru to enable a fake reportbooru
    # server for development purposes.
    def reportbooru_server
    end

    def reportbooru_key
    end

    # The URL for the IQDB server (https://github.com/danbooru/iqdb). Optional.
    # Used for dupe detection and reverse image searches. Set this to
    # http://localhost:3000/mock/iqdb to enable a fake iqdb server for
    # development purposes.
    def iqdb_url
      # "http://localhost:3000/mock/iqdb"
    end

    # The URL for the Danbooru Autotagger service (https://github.com/danbooru/autotagger). Optional.
    #
    # Used for the AI tagging feature. Set this to http://localhost:3000/mock/autotagger
    # to enable a fake server for development purposes, or do
    # `docker run --rm -p 5000:5000 ghcr.io/danbooru/autotagger` to run a real server.
    def autotagger_url
      # "http://localhost:3000/mock/autotagger"
      # "http://localhost:5000"
    end

    def aws_credentials
      Aws::Credentials.new(Danbooru.config.aws_access_key_id, Danbooru.config.aws_secret_access_key)
    end

    def aws_access_key_id
    end

    def aws_secret_access_key
    end

    def aws_sqs_region
    end

    def aws_sqs_archives_url
    end

    # If `captcha_site_key` and `captcha_secret_key` are set, then captchas will be enabled on the signup page to
    # protect the site against spambots. This uses the free Cloudflare Turnstile service.
    #
    # By default in development mode, we use a dummy captcha that always passes.
    #
    # https://developers.cloudflare.com/turnstile/get-started/#get-a-sitekey-and-secret-key
    def captcha_site_key
      # https://developers.cloudflare.com/turnstile/reference/testing/#dummy-sitekeys-and-secret-keys
      "3x00000000000000000000FF" if Rails.env.development? # A dummy key that always forces an interactive challenge
    end

    def captcha_secret_key
      # https://developers.cloudflare.com/turnstile/reference/testing/#dummy-sitekeys-and-secret-keys
      "1x0000000000000000000000000000000AA" if Rails.env.development? # A dummy key that always passes
    end

    # Akismet API key. Used for Dmail spam detection. http://akismet.com/signup/
    def rakismet_key
    end

    def rakismet_url
      Danbooru.config.canonical_url
    end

    # API key for https://ipregistry.co. Used for looking up IP address
    # information and for detecting proxies during signup.
    def ip_registry_api_key
      nil
    end

    # Cloudflare API token. Used to purge URLs from Cloudflare's cache when a
    # post is replaced. The token must have 'zone.cache_purge' permissions.
    # https://support.cloudflare.com/hc/en-us/articles/200167836-Managing-API-Tokens-and-Keys
    def cloudflare_api_token
    end

    # The Cloudflare zone ID. This is the domain that cached URLs will be purged from.
    def cloudflare_zone
    end

    # Google Cloud API key. Used for exporting data to BigQuery and to Google
    # Cloud Storage. Should be the JSON key object you get after creating a
    # service account. Must have the "BigQuery User" and "Storage Admin" roles.
    #
    # * Go to https://console.cloud.google.com/iam-admin/serviceaccounts and create a service account.
    # * Go to "Keys" and add a new key.
    # * Go to https://console.cloud.google.com/iam-admin/iam and add the
    #   BigQuery User and Storage Admin roles to the service account.
    # * Paste the JSON key file here.
    def google_cloud_credentials
    end

    # The URL for the recommender server (https://github.com/evazion/recommender).
    # Optional. Used to generate post recommendations.
    # Set to http://localhost/mock/recommender to enable a fake recommender
    # server for development purposes.
    def recommender_server
    end

    # Uncomment to enable the Redis cache store. Caching is optional for
    # small boorus but highly recommended for large multi-user boorus. Redis is
    # required to enable saved searches.
    def redis_url
      # "redis://localhost:6379"
    end

    # The password the booru's Redis asks for (its requirepass line), sent
    # beside redis_url, never in it. Set DANBOORU_REDIS_PASSWORD in .env.local.
    def redis_password
    end

    # True if the Winter Sale is active.
    def is_promotion?
      false
    end

    # The end date of the Winter Sale.
    def winter_sale_end_date
    end

    # The forum topic linked to in the Winter Sale notice.
    def winter_sale_forum_topic_id
    end

    # A list of emojis supported in DText.
    def dtext_emojis
      @dtext_emojis ||= {
        # This defines an emoji called :smile: that is replaced with 😄.
        "smile" => "😄",
      }
    end

    def reactions
      {}
    end

    # A hash of site names to a function taking a tag name and returning a URL for
    # tag searches on that site. Used to render other names links on wiki pages.
    def tag_lookup_sites
      {
        Pixiv: ->(name) { "https://www.pixiv.net/tags/#{Danbooru::URL.escape(name)}/artworks" },
        Twitter: ->(name) { "https://x.com/hashtag/#{Danbooru::URL.escape(name)}" },
        Bluesky: ->(name) { "https://bsky.app/hashtag/#{Danbooru::URL.escape(name)}" },
        Weibo: ->(name) { "https://s.weibo.com/weibo?q=%23#{Danbooru::URL.escape(name)}%23" },
        Lofter: ->(name) { "https://www.lofter.com/tag/#{Danbooru::URL.escape(name)}" },
        Tumblr: ->(name) { "https://www.tumblr.com/tagged/#{Danbooru::URL.escape(name).tr("_", " ")}" },
      }
    end
  end

  EnvironmentConfiguration = Struct.new(:config) do
    # A live setting answers from the box's file first (LiveSettings), then
    # the environment, then the local config and the defaults.
    def method_missing(method, *args)
      return LiveSettings.fetch(method) if args.empty? && LiveSettings.live?(method)

      var = ENV["DANBOORU_#{method.to_s.upcase.chomp("?")}"]

      var.presence || config.send(method, *args)
    end
  end
end
