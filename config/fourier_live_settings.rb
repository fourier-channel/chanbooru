# frozen_string_literal: true

require "yaml"

module Danbooru
  # LIVE SETTINGS: the values the booru reads on every use, kept in a file on
  # the box and re-read when it changes, so changing one needs no restart
  # (Developer, 2026-12-19, coordinator #2464). Before this, every one of them
  # was a method in production's danbooru_local_config.rb, which is read once
  # at boot: retired sections, the restricted tags, pixel formats and
  # default_user_level each cost a container recreate to move, and the
  # importers' rate limits cost image rebuilds.
  #
  # WHERE. FOURIER_LIVE_SETTINGS names the file; compose points it at
  # /fourier-config/settings.yml, the directory mounted read-only from the box
  # (production: /opt/danbooru/fourier-config/settings.yml, root-owned). Canon
  # is fourier-basis ops/hetzner/danbooru/settings.yml. Unset -- development
  # and the tests -- there is no file and Danbooru.config answers as before.
  #
  # WHO. Exactly who could change these before: root on the box. The file is
  # outside the database and the release, and nothing in the app writes it.
  #
  # HOW. Danbooru.config consults this first for each name in SCHEMA
  # (EnvironmentConfiguration#method_missing), then the environment, the local
  # config and the defaults as before. The file is re-read when its size,
  # mtime or inode moves -- one stat per read, never a timer -- and on every
  # read while it is under a second old (settling?).
  #
  # A BROKEN FILE IS REFUSED, LOUDLY (Developer, 2026-12-19, q-live-bad-file:
  # "Keep the last good copy, loudly"). With the file named, every name in
  # SCHEMA must be in it with a value of the right shape, and no other name
  # may be; nothing ever falls back to a default. A missing, unreadable or
  # malformed file, a missing name or a wrong value is refused whole: a
  # running process keeps every value of the last file that loaded, says what
  # is wrong and how to fix it in the log (once per fault), turns /up's health
  # document red with the fault and fix (coherence's chanbooru-up lamp; no path
  # or value, as /up can be reached from outside), and check! fails, until the file
  # is fixed, which is the whole fix, with no restart. A process that has
  # loaded no good copy -- one starting while the file is broken -- has
  # nothing to keep, so every live setting raises LiveSettings::Error naming
  # the fault and the fix: the booru does not start on a broken file.
  #
  # WHAT IS NOT HERE, and why: values read once at boot, where a live change
  # would be half-applied -- max_concurrency sizes thread and connection pools,
  # and app_name and contact_email are fixed into the mailer's default sender
  # when its class loads; troll_jail_tag, which names a tag posts already
  # carry, so changing it un-jails every jailed post; and the code in the
  # local config (storage_manager, media_asset_file_url) and the addresses
  # nginx and the media gate are set up against (fourier_gate_path,
  # fourier_media_origin). A name is added to SCHEMA only with a test that
  # changes it under a running process (test/unit/live_settings_test.rb).
  module LiveSettings
    # message: the fault with the file's path, its value and the fix, for the
    # log and for a refusal. lamp: the same fault with no path and no value,
    # for /up, which can be reached from outside.
    class Error < StandardError
      attr_reader :lamp

      def initialize(message, lamp = message)
        super(message)
        @lamp = lamp
      end
    end

    LAMP_FIX = "Fix: correct the file against its canon in fourier-basis (the booru's log names the fault in full); no restart is needed"

    # A word: what retired_sections, restricted_tags and pixel formats hold.
    WORD = /\A\S+\z/
    ORIGIN = %r{\Ahttps://[a-z0-9.-]+(:\d+)?\z}

    # Each live setting, by its config method's name without a trailing "?",
    # and the shape its value must have.
    SCHEMA = {
      "retired_sections" => :word_list,
      "restricted_tags" => :word_list,
      "extra_video_pix_fmts" => :word_list,
      "frame_ancestor_origins" => :origin_list,
      "gate3_matrix_posts_enforced" => :boolean,
      "enable_signup" => :boolean,
      "signup_requires_token" => :boolean,
      "logout_page_retired" => :boolean,
      "default_user_level" => :level,
      "full_browsing_level" => :level,
      "deleted_post_visibility_level" => :level,
      "status_page_visibility_level" => :level,
      "restricted_browsing_per_page" => :count,
      "default_experience_preset" => :preset,
      "contact_page_html" => :text,
      "importer_posts_create_rate_limit" => :rate_limit,
      "importer_uploads_create_rate_limit" => :rate_limit,
      "importer_artist_commentaries_write_rate_limit" => :rate_limit,
    }.freeze

    SHAPES = {
      word_list: "a list of words with no spaces",
      origin_list: "a list of https origins, like https://tc.41chan.net",
      boolean: "true or false",
      level: "a user level name, like member or admin",
      count: "a whole number above 0",
      preset: "an interface preset name",
      text: "text",
      rate_limit: "a mapping with per_minute (a number above 0) and burst (a whole number above 0)",
    }.freeze

    @mutex = Mutex.new
    @good = nil   # { file:, value: } of the last file that loaded
    @seen = nil   # the stamp last read, good or broken
    @fault = nil  # what is wrong with the file now (an Error); nil when it loads

    module_function

    def path
      ENV["FOURIER_LIVE_SETTINGS"].presence
    end

    # Does Danbooru.config answer this name from the file?
    def live?(name)
      path.present? && SCHEMA.key?(name.to_s.chomp("?"))
    end

    def fetch(name)
      settings.fetch(name.to_s.chomp("?"))
    end

    # @return [Hash{String => Object}] every live setting of the last file
    #   that loaded, re-read when the file changed
    # @raise [Error] when no good copy has loaded in this process
    def settings
      file = path
      @mutex.synchronize do
        refresh(file)
        raise @fault unless @good && @good[:file] == file

        @good[:value]
      end
    end

    # What is wrong with the file now, with its fix; nil when it loads or
    # when no file is named.
    def fault
      current_fault&.message
    end

    # The fault for /up's health document: no path, no value, and the fix.
    def lamp
      error = current_fault
      "#{error.lamp}; the last good copy is in force. #{LAMP_FIX}" if error
    end

    def current_fault
      file = path
      return if file.nil?

      @mutex.synchronize do
        refresh(file)
        @fault
      end
    end

    # Read the file again if it changed; called under @mutex.
    def refresh(file)
      stat = File.stat(file)
      stamp = [file, stat.size, stat.mtime.to_f, stat.ino]
      return if @seen == stamp && !settling?(stat)

      @seen = stamp
      @good = { file: file, value: load(file) }
      @fault = nil
    rescue SystemCallError => e
      @seen = nil
      errno = e.class.name.demodulize
      broken(file, Error.new("the live settings file #{file} cannot be read (#{errno}). Fix: restore it from fourier-basis ops/hetzner/danbooru/settings.yml, readable by the app's user (uid 1000); no restart is needed", "settings.yml cannot be read (#{errno})"))
    rescue Error => e
      broken(file, e)
    end

    def broken(file, error)
      unless error.message == @fault&.message
        kept = (@good && @good[:file] == file) ? "the last good copy stays in force" : "no good copy has loaded, so every live setting refuses"
        Rails.logger.error("[live_settings] #{error.message} (#{kept}; /up is red until it is fixed)")
      end
      @fault = error
    end

    def load(file)
      doc = YAML.safe_load_file(file, aliases: false)
      raise Error.new("#{file} is not a mapping of setting names to values. #{FIX}", "settings.yml is not a mapping of setting names to values") unless doc.is_a?(Hash)

      unknown = doc.keys.map(&:to_s) - SCHEMA.keys
      raise Error.new("#{file} names #{unknown.join(", ")}, not a live setting. #{FIX}", "settings.yml names #{unknown.join(", ")}, not a live setting") if unknown.any?

      missing = SCHEMA.keys - doc.keys
      raise Error.new("#{file} lacks #{missing.join(", ")}; every live setting is in the file, so none falls back to a default. #{FIX}", "settings.yml lacks #{missing.join(", ")}") if missing.any?

      doc.to_h { |name, value| [name, convert(file, name, value)] }.freeze
    rescue Psych::Exception => e
      raise Error.new("#{file} is not valid YAML (#{e.message}). #{FIX}", "settings.yml is not valid YAML")
    end

    FIX = "Fix: edit it to match fourier-basis ops/hetzner/danbooru/settings.yml (each setting and its shape are in chanbooru config/fourier_live_settings.rb); no restart is needed"

    def convert(file, name, value)
      shape = SCHEMA.fetch(name)
      converted = case shape
      in :word_list then value if value.is_a?(Array) && value.all? { |v| v.is_a?(String) && WORD.match?(v) }
      in :origin_list then value if value.is_a?(Array) && value.all? { |v| v.is_a?(String) && ORIGIN.match?(v) }
      in :boolean then value if [true, false].include?(value)
      in :level then User::Levels.const_get(value.upcase) if value.is_a?(String) && User::Levels.constants.map(&:to_s).include?(value.upcase)
      in :count then value if value.is_a?(Integer) && value > 0
      in :preset then value if Interface::TABLE.map(&:name).include?(value)
      in :text then value if value.is_a?(String) && value.present?
      in :rate_limit then rate_limit(value)
      end
      raise Error.new("#{file}: #{name} is #{value.inspect}, and it must be #{SHAPES.fetch(shape)}. #{FIX}", "settings.yml: #{name} must be #{SHAPES.fetch(shape)}") if converted.nil?

      converted.freeze
    end

    def rate_limit(value)
      return unless value.is_a?(Hash) && value.keys.map(&:to_s).sort == %w[burst per_minute]

      per_minute = value["per_minute"]
      burst = value["burst"]
      { per_minute: per_minute.to_f, burst: burst } if per_minute.is_a?(Numeric) && per_minute > 0 && burst.is_a?(Integer) && burst > 0
    end

    # A file written in the last second is read again on every use: an
    # in-place write of the same length inside one kernel timestamp tick (about
    # 4 ms) leaves size, mtime and inode as they were (fourier-sampling #2515).
    # Once the mtime is a second old, any later write moves it.
    def settling?(stat)
      Time.current - stat.mtime < 1
    end

    # Read a file as the booru would, without using it: a candidate edit
    # before it is moved into place, or (with no argument) the file in use,
    # which fails while it is broken (settings.yml's header says how).
    # @raise [Error] naming the fault and the fix
    def check!(file = path)
      load(file)
    rescue SystemCallError => e
      raise Error, "#{file} cannot be read (#{e.class.name.demodulize}). #{FIX}"
    end

    def reset!
      @mutex.synchronize { @good = @seen = @fault = nil }
    end
  end
end
