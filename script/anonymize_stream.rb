# frozen_string_literal: true

# The streaming form of script/anonymize_for_dev.sql (coordinator #2141,
# design #2150/#2157, go #2158). The dev booru's database loads only
# anonymized rows: pg_restore emits production's table data, this filter
# rewrites or drops each row, psql loads what comes out, and indexes are built
# once afterwards. The rules are the SQL anonymizer's, statement for
# statement; script/anonymize_stream_compare/run.sh runs both on the same rows
# and compares every table.
#
#   ruby script/anonymize_stream.rb --cfg cfg.json --expected-head <version> \
#     --canary canary.copy --report report.json \
#     3< <(pg_restore --section=data -f - dump) < <(pg_restore --section=data -f - dump) | psql ...
#
# --pass1 PATH: where pass 1's data stream is read from (default /dev/fd/3).
#   A FIFO bind-mounted into the filter's container works where fd 3 cannot
#   reach it (docker forwards only stdin, stdout and stderr).
# Lines outside COPY blocks (SEQUENCE SET's setval calls among them) pass
# through pass 2 unchanged, as do the COPY header lines.
# --canary: COPY data (pg_dump --data-only) of the rows verify phase=canaries
#   planted in an empty copy of the schema. Read in both passes like
#   production rows, each table's after its production rows; refused if a
#   canary id is not above that table's largest production id.
# --report: JSON, names and counts only: the canary rows the output holds
#   (table, key column, key), shape(input) and shape(output) as
#   script/anonymize_stream_shape.rb counts them. verify phase=stream reads it.
# --ledger-out: test runs only (refused without --test-key): writes the
#   ledger pass 1 built, one JSON [kind, value] per line, for the comparison
#   with the SQL's ledger. Never given on real data: it is the originals.
#
# Pass 1 also builds the ledger of every original identity string
# (script/anonymize_stream_ledger.rb, the ledger of verify phase=before), and
# pass 2 checks every row against it before writing it: a hit refuses the run
# (exit 2). So do an account keeping its original password hash and a post
# version keeping a creator-private tag of its post (verify phase=after's
# ledger checks).
#
# Two passes over the same data, one process, so the maps stay in memory and
# never touch a disk (they hold real names):
#   pass 1 (fd 3 or --pass1) reads every table, builds the name and tag maps and the
#                  sets the row drops need, and refuses on any collision
#                  before a byte of pass 2 is read;
#   pass 2 (stdin) rewrites each COPY block to stdout.
# stderr carries counts only, one line per table, and refusals with their
# remedy (exit 2). No value from either stream is ever printed; the only names
# printed are the dev logins (pseudonyms, or names cfg keeps) and the dev
# password made for them, as the SQL anonymizer prints them.
#
# Plain Ruby, stdlib plus bcrypt, with no Rails loaded: run it with the app's
# bundle (bundle exec ruby). The Rails cops' helpers (blank?, pluck,
# index_with) do not exist here.
# rubocop:disable Rails

require "json"
require "openssl"
require "digest"
require "optparse"
require "bcrypt"
require_relative "anonymize_stream_shape"
require_relative "anonymize_stream_ledger"

module AnonStream
  module_function

  SQL_PATH = File.expand_path("anonymize_for_dev.sql", __dir__)
  STRUCTURE_PATH = File.expand_path("../db/structure.sql", __dir__)
  # The SQL drift guard's text-like types: these, any array, any user-defined type.
  TEXT_TYPES = /\A(text|character varying|character|json|jsonb|inet|cidr|uuid|bytea|xml|tsvector|macaddr|macaddr8)\b|\[\]\z|\Apublic\./
  FILLER = " lorem ipsum dolor sit amet"

  class Refusal < StandardError; end

  def refuse(msg, fix)
    raise Refusal, "#{msg} -- fix: #{fix}"
  end

  # --- COPY text format ----------------------------------------------------
  COPY_UNESCAPE = { "b" => "\b", "f" => "\f", "n" => "\n", "r" => "\r", "t" => "\t", "v" => "\v" }.freeze
  COPY_ESCAPE = { "\\" => "\\\\", "\b" => "\\b", "\f" => "\\f", "\n" => "\\n", "\r" => "\\r", "\t" => "\\t", "\v" => "\\v" }.freeze

  def dec(field)
    return nil if field == "\\N"
    return field unless field.include?("\\")

    field.gsub(/\\(?:([0-7]{1,3})|x(\h{1,2})|(.))/m) do
      if $1 then $1.to_i(8).chr
      elsif $2 then $2.to_i(16).chr
      else COPY_UNESCAPE.fetch($3, $3)
      end
    end.force_encoding(Encoding::UTF_8)
  end

  def enc(value)
    return "\\N" if value.nil?

    value.to_s.gsub(/[\\\b\f\n\r\t\v]/, COPY_ESCAPE)
  end

  # text[] literal, after COPY unescaping. nil elements are SQL NULLs.
  def arr_parse(s)
    return nil if s.nil?
    body = s[1..-2]
    return [] if body.empty?

    out = []
    i = 0
    while i <= body.length
      if body[i] == '"'
        j = i + 1
        buf = +""
        while body[j] != '"'
          if body[j] == "\\" then buf << body[j + 1]
                                  j += 2
          else
            buf << body[j]
            j += 1
          end
        end
        out << buf
        i = j + 2
      else
        j = body.index(",", i) || body.length
        raw = body[i...j]
        out << (raw.casecmp?("NULL") ? nil : raw)
        i = j + 1
      end
    end
    out
  end

  def arr_emit(a)
    return nil if a.nil?

    body = a.map do |e|
      if e.nil? then "NULL"
      elsif e.empty? || e.casecmp?("null") || e.match?(/[{},"\\\s]/) then "\"#{e.gsub(/["\\]/) { "\\#{it}" }}\""
      else e
      end
    end
    "{#{body.join(",")}}"
  end

  # jsonb's text form, for a length the SQL measures with value::text.
  # A JSON number kept as its lexeme. The input is pg_dump's jsonb text, which is
  # already Postgres's canonical numeric form (1.50 keeps its scale), so the
  # lexeme is exactly what jsonb would print and what it reloads to.
  RawNum = Struct.new(:s) do
    def to_s = s
    def to_json(*) = s
  end

  def jsonb_text(v)
    case v
    when Hash then "{#{v.sort_by { |k, _| [k.bytesize, k.b] }.map { |k, x| "#{JSON.generate(k)}: #{jsonb_text(x)}" }.join(", ")}}"
    when Array then "[#{v.map { jsonb_text(it) }.join(", ")}]"
    when nil then "null"
    when RawNum then v.to_s
    else JSON.generate(v)
    end
  end

  # --- the SQL file is the rulebook -----------------------------------------
  def load_rulebook
    sql = File.read(SQL_PATH)
    block = sql[/regexp_split_to_table\(\$cls\$\n(.*?)\$cls\$/m, 1] or refuse("no classification block in #{SQL_PATH}", "restore the $cls$ block")
    cls = block.lines.map(&:strip).reject(&:empty?).each_with_object({}) do |line, h|
      t, entries = line.split(":", 2)
      entries.split.each do |e|
        c, a = e.split("=")
        h[[t.strip, c]] = a
      end
    end
    modcat = sql[/INSERT INTO anon_modcat VALUES\n(.*?);/m, 1] or refuse("no anon_modcat list in #{SQL_PATH}", "restore it")
    meta_re = sql[/WHERE e\.key ~ '(\^\(File\|PNG[^']*)'/, 1] or refuse("no meta() key pattern in #{SQL_PATH}", "restore pg_temp.meta")
    meta_in = sql[/OR e\.key IN \((.*?)\)\n/m, 1] or refuse("no meta() key list in #{SQL_PATH}", "restore pg_temp.meta")
    gen_re = sql[/SELECT CASE WHEN e\.key ~ '([^']*)'/, 1] or refuse("no genfields() key pattern in #{SQL_PATH}", "restore pg_temp.genfields")
    gen_in = sql[/OR lower\(e\.key\) IN \((.*?)\)\n/m, 1] or refuse("no genfields() key list in #{SQL_PATH}", "restore pg_temp.genfields")
    {
      cls: cls,
      modcat: modcat.scan(/\((\d+),'([a-z_]+)'\)/).to_h { |id, name| [id.to_i, name] },
      meta_re: Regexp.new("\\A#{meta_re[1..-2]}\\z"),
      meta_in: meta_in.scan(/'([^']+)'/).flatten,
      gen_re: Regexp.new("\\A#{gen_re[1..-2]}\\z"),
      gen_in: gen_in.scan(/'([^']+)'/).flatten,
    }
  end

  # Column names and types per public table, from structure.sql.
  def load_structure
    File.read(STRUCTURE_PATH).scan(/^CREATE (?:UNLOGGED )?TABLE public\.(\w+) \(\n(.*?)\n\)/m).to_h do |t, cols|
      [t, cols.lines.map(&:strip).reject { it.start_with?("CONSTRAINT") }.to_h do |l|
        n, ty = l.split(" ", 2)
        [n.delete('"'), ty.sub(/ (DEFAULT|NOT NULL|GENERATED|COLLATE).*\z/m, "").chomp(",")]
      end]
    end
  end

  # --- the run --------------------------------------------------------------
  # One run: the rulebook, both passes and every map. Its length is the
  # rulebook's (one method per SQL rule), so the class-length cop is off here.
  class Run # rubocop:disable Metrics/ClassLength
    include AnonStream

    attr_reader :log, :shape_input, :shape_output, :canary_keys

    def initialize(cfg:, expected_head:, canary: nil, test_key: nil, ledger_out: nil, log: $stderr)
      @cfg = cfg
      @expected_head = expected_head
      @log = log
      @rules = AnonStream.load_rulebook
      @structure = AnonStream.load_structure
      check_cfg
      if test_key
        AnonStream.refuse("a fixed key was given for a real configuration", "a test key is only for a configuration whose matrix_server ends in .example") unless @cfg["matrix_server"].to_s.end_with?(".example")
        @key = [test_key].pack("H*")
      else
        @key = OpenSSL::Random.random_bytes(32)
      end
      @devpw = [OpenSSL::Random.random_bytes(15)].pack("m0").tr("+/=", "xyz")
      check_rulebook
      @shape_tables = Shape.sql_contract
      @canary = canary ? load_canaries(canary) : {}
      AnonStream.refuse("--ledger-out writes the originals", "give it only with --test-key, on test data") if ledger_out && !test_key
      @ledger_out = ledger_out
    end

    # The canary file's COPY blocks: table => [columns, lines].
    def load_canaries(path)
      blocks = {}
      File.open(path) { |io| each_block(io) { |t, cols, lines| blocks[t] = [cols, lines.to_a] } }
      refuse("the canary file #{path} holds no rows", "dump the tables verify phase=canaries printed (pg_dump --data-only)") if blocks.values.sum { it[1].size }.zero?
      blocks
    end

    def new_shape
      Shape.new(row_tables: @shape_tables, server: @server, jail: Array(@cfg["jail_names"]).map { it.to_s.downcase },
                jail_tag: @cfg["jail_tag"].to_s, pseudonymized: @prefixes.select { it["action"] == "pseudonymize" }.map { it["prefix"] },
                matrix_prefixes: @matrix_prefixes)
    end

    def check_cfg
      @keep = Array(@cfg["keep_names"]).map { it.to_s.strip.downcase }.reject(&:empty?).uniq
      refuse("cfg.keep_names is empty", "generate cfg with script/anonymize_for_dev_config.rb") if @keep.empty?
      refuse("cfg.matrix_server is empty", "regenerate cfg") if @cfg["matrix_server"].to_s.empty?
      @prefixes = Array(@cfg["prefixes"])
      if @prefixes.any? { |p| !%w[keep pseudonymize].include?(p["action"]) || p["prefix"].to_s !~ /\A[a-z0-9]{1,16}_\z/ }
        refuse("cfg.prefixes has a prefix with no valid rule", "every creator prefix needs action keep or pseudonymize in script/anonymize_for_dev_config.rb RULES")
      end
      pse = @prefixes.select { it["action"] == "pseudonymize" }.map { it["prefix"] }.sort_by { |p| [-p.length, p] }
      refuse("cfg.prefixes pseudonymizes nothing", "check RULES") if pse.empty?
      @pseud = /\A(#{pse.join("|")})(.+)\z/m
      @pseud_any = /\A(?:#{pse.join("|")})/
      @matrix_prefixes = @prefixes.select { it["provenance"].to_s.downcase == "matrix" }.map { it["prefix"] }
      @server = @cfg["matrix_server"].to_s.downcase
    end

    # Every column the SQL rewrites has a rule here, and every text-like
    # column of every table is classified (the SQL's drift guard, by file).
    def check_rulebook
      cls = @rules[:cls]
      live = @structure.flat_map { |t, cols| cols.select { |_, ty| ty.match?(TEXT_TYPES) }.keys.map { [t, it] } }
      missing = live - cls.keys
      stale = cls.keys - live
      refuse("unclassified columns: #{missing.map { it.join(".") }.sort.join(", ")}", "classify each in script/anonymize_for_dev.sql and give it a rule in both anonymizers") if missing.any?
      refuse("classified columns missing from structure.sql: #{stale.map { it.join(".") }.sort.join(", ")}", "the checkout and the schema disagree") if stale.any?
      unruled = cls.reject { |_, a| %w[keep purge].include?(a) }.keys.reject { |t, c| REWRITES.fetch(t, []).include?(c) }
      refuse("no streaming rule for #{unruled.map { it.join(".") }.sort.join(", ")}", "write the rule in script/anonymize_stream.rb as the SQL does it") if unruled.any?
      @purge = cls.select { |_, a| a == "purge" }.keys.map(&:first).uniq
    end

    # --- keyed hashes, as pg_temp.h / pg_temp.b64 ---------------------------
    def h(s) = OpenSSL::HMAC.hexdigest("SHA256", @key, s.b)
    def b64(s, n) = [OpenSSL::HMAC.digest("SHA256", @key, s.b)].pack("m0")[0, n].tr("+/", "-_")

    def fill(p, label)
      return nil if p.nil?
      return "" if p.empty?

      n = p.length.clamp(label.length, 100_000)
      pad = n - label.length
      "#{label}#{(FILLER * ((pad / FILLER.length) + 1))[0, pad]}"
    end

    def host(p)
      (p.downcase == @server) ? p.downcase : "h#{h("host:#{p.downcase}")[0, 12]}.invalid"
    end

    def words(p)
      return [p] unless p.match?(/[a-zA-Z0-9]{2}/)

      p.split(%r{[ _+:;!./()-]+}).map { it.gsub(/\A[^a-zA-Z0-9]+|[^a-zA-Z0-9]+\z/, "") }.reject(&:empty?)
    end

    def user_shaped?(s) = s.match?(/\Auser_[0-9]+\z/i)

    def nm(p)
      return p if p.nil? || p.empty?
      return p if @keep.include?(p.downcase) || user_shaped?(p)

      @namemap[p.downcase] || "unknown_#{h("unknown:#{p.downcase}")[0, 8]}"
    end

    def tm(p) = p.nil? ? nil : (@tagmap[p] || p)

    def tm_arr(a, drop = nil)
      return nil if a.nil?

      a.reject { |e| !e.nil? && drop&.include?(e) }.map { |e| e && (@tagmap[e] || e) }
    end

    def tm_tagstr(p, drop = nil)
      return nil if p.nil?

      p.split(/ /, -1).reject { |e| e.empty? || drop&.include?(e) }.map { |e| @tagmap[e] || e }.uniq.sort.join(" ")
    end

    def mx(p)
      return p if p.nil? || p.empty?

      if (m = p.match(/\A@([^:]+):(.+)\z/m))
        "@#{nm(m[1].downcase)}:#{host(m[2])}"
      else
        "@unknown_#{h("mxid:#{p.downcase}")[0, 12]}:invalid.invalid"
      end
    end

    def poster(p)
      return nil if p.nil?

      if (m = p.match(/\Adiscord:([0-9]+)\z/))
        "discord:1#{(h("discord:#{m[1]}")[0, 15].to_i(16) % 1_000_000_000_000_000_000).to_s.rjust(18, "0")}"
      else
        mx(p)
      end
    end

    def mxc(p)
      return nil if p.nil?

      if (m = p.match(%r{\Amxc://([^/]+)/.+\z}m))
        "mxc://#{host(m[1])}/#{b64("mxc:#{p}", 24)}"
      else
        "mxc://invalid.invalid/#{h("mxc:#{p}")[0, 24]}"
      end
    end

    def room(p)
      return nil if p.nil?

      if (m = p.match(/\A![^:]+:(.+)\z/m))
        "!#{b64("room:#{p}", 18)}:#{host(m[1])}"
      else
        "!#{h("room:#{p}")[0, 18]}:invalid.invalid"
      end
    end

    FOURCHAN = %r{\Ahttps?://(boards\.4chan(nel)?\.org|i\.4cdn\.org|is2?\.4chan\.org)(/|\z)}i

    def url(p)
      return p if p.nil? || p.gsub(/\A +| +\z/, "").empty?
      return mxc(p) if p.match?(%r{\Amxc://}i)
      return p if p.match?(FOURCHAN) && !p.include?("@")

      "https://source.invalid/#{h("url:#{p}")[0, 20]}"
    end

    def tagq(p)
      return p if p.nil? || p.empty?
      return @tagmap[p] if @tagmap.key?(p)

      if (m = p.downcase.match(@pseud))
        return "#{m[1]}*" if m[2].match?(/[*?]/)
        return p.downcase if @keep.include?(m[2])

        return m[1] + nm(m[2])
      end
      p
    end

    USER_METATAGS = %w[user approver commenter comm noter noteupdater artcomm commentaryupdater flagger appealer upvote downvote fav ordvote ordfav reacted].freeze

    def qtok(p)
      return p if p.nil? || p.empty?

      pre = p[/\A[-~]*/]
      body = p[pre.length..]
      mt = body[/\A([a-z_]+):/, 1]
      val = body[/\A[a-z_]+:(.*)\z/m, 1]
      head = "#{pre}#{body.split(":", 2).first}:"
      case mt
      when *USER_METATAGS then head + (val.match?(/\A(any|none|!?[0-9]+)?\z/i) ? val : nm(val))
      when "pool", "ordpool" then head + (val.match?(/\A(any|none|series|collection|[0-9]+)?\z/i) ? val : (@poolmap[val.downcase] || "pool_0"))
      when "favgroup", "ordfavgroup" then head + (val.match?(/\A(any|none|[0-9]+)?\z/i) ? val : (@favgroupmap[val.downcase] || "group_0"))
      when "search" then head + (val.match?(/\A(all)?\z/i) ? val : (@labelmap[val.downcase] || "label_0"))
      when "source" then head + url(val)
      when "ai", "unaliased" then head + tagq(val)
      else pre + tagq(body)
      end
    end

    def qstr(p)
      return p if p.nil? || p.empty?

      p.delete("\r").split("\n", -1).map { |l| l.split(/ /, -1).map { qtok(it) }.join(" ") }.join("\n")
    end

    def jail_reason(p)
      return nil if p.nil?
      return p if p == "troll jail"
      return "troll jail: redacted" unless p.start_with?("troll jail: ")

      rest = p[12..]
      if (m = rest.match(/\Amoderator (\S+), from the post page\z/))
        "troll jail: moderator #{nm(m[1])}, from the post page"
      elsif (m = rest.match(/\A(\S+) banished a tag, from the review queue\z/))
        "troll jail: #{nm(m[1])} banished a tag, from the review queue"
      elsif (m = rest.match(/\Aan unknown account (tagged a deleted post|deleted a post tagged) (\S+)\z/))
        "troll jail: an unknown account #{m[1]} #{tm(m[2])}"
      elsif (m = rest.match(/\A(\S+) (tagged a deleted post|deleted a post tagged) (\S+)\z/))
        "troll jail: #{nm(m[1])} #{m[2]} #{tm(m[3])}"
      elsif rest.match?(/\A[a-z][a-z0-9_ ,.'-]{0,100}\z/) &&
          rest.split(/[^a-z0-9_.=-]+/).none? { @namemap.key?(it) } &&
          rest.split(/[ ,]+/).none? { @tagmap.key?(it) }
        p
      else
        "troll jail: redacted"
      end
    end

    def del_reason(p) = p&.start_with?("troll jail") ? jail_reason(p) : "reason redacted"

    def meta(raw)
      return nil if raw.nil?

      v = JSON.parse(raw, decimal_class: RawNum)
      return JSON.generate("{}") unless v.is_a?(Hash)

      r = @rules
      out = {}
      v.each { |k, x| out[k] = x if k.match?(r[:meta_re]) || r[:meta_in].include?(k) }
      v.each_key { |k| out[k] = "redacted" if %w[PNG:Parameters PNG:Sd-metadata PNG:Dream].include?(k) }
      out["PNG:Software"] = v["PNG:Software"] if v["PNG:Software"] == "NovelAI"
      out["PNG:Title"] = v["PNG:Title"] if v["PNG:Title"] == "AI generated image"
      if v.key?("PNG:Description")
        d = v["PNG:Description"]
        out["PNG:Description"] = "masterpiece" if (d.is_a?(String) ? d : jsonb_text(d)).match?(/masterpiece|best quality/)
      end
      JSON.generate(out)
    end

    def genfields(raw)
      v = raw.nil? ? nil : JSON.parse(raw, decimal_class: RawNum)
      return "{}" unless v.is_a?(Hash)

      r = @rules
      rank = v.keys.sort_by(&:b).each_with_index.to_h { |k, i| [k, i + 1] }
      out = {}
      v.each do |k, x|
        nk = (k.match?(r[:gen_re]) || r[:gen_in].include?(k.downcase)) ? k : "png:key#{rank[k]}"
        len = x.is_a?(String) ? x.length : jsonb_text(x).length
        n = len.clamp(8, 100_000)
        out[nk] = "redacted#{" x" * n}"[0, n]
      end
      JSON.generate(out)
    end

    # ======================================================================
    # PASS 1: harvest
    # ======================================================================
    HARVEST = {
      "users" => %w[id name level is_deleted matrix_id favorite_tags blacklisted_tags],
      "user_name_change_requests" => %w[original_name desired_name],
      "creator_galleries" => %w[id slug matrix_id matrix_contact],
      "character_claims" => %w[tag_name creator_slug],
      "fourier_post_creators" => %w[mxid],
      "matrix_media" => %w[mxc uploader room_ids],
      "fourier_generation_metadata" => %w[poster],
      "tags" => %w[id name category post_count],
      "tag_versions" => %w[name],
      "tag_aliases" => %w[antecedent_name consequent_name],
      "tag_implications" => %w[antecedent_name consequent_name],
      "artists" => %w[name group_name other_names],
      "artist_versions" => %w[name group_name other_names],
      "wiki_pages" => %w[title other_names],
      "wiki_page_versions" => %w[title other_names],
      "artist_claims" => %w[tag_name],
      "creator_tag_releases" => %w[tag_name],
      "tag_grants" => %w[tag],
      "landing_categories" => %w[tags],
      "bulk_update_requests" => %w[tags script],
      "saved_searches" => %w[query labels],
      "mod_actions" => %w[category description],
      "post_flags" => %w[reason],
      "tag_quarantines" => %w[tag_id state],
      "pools" => %w[id name],
      "favorite_groups" => %w[id name],
      "posts" => %w[md5 room_ids],
      "media_assets" => %w[id md5],
      "post_replacements" => %w[media_asset_id old_media_asset_id],
      "upload_media_assets" => %w[upload_id media_asset_id],
      "post_mxcs" => %w[mxc],
      "schema_migrations" => %w[version],
      "ar_internal_metadata" => %w[key],
    }.freeze

    def pass1(io)
      @h = Hash.new { |hh, k| hh[k] = [] }
      @tagsrc = {}
      @fts_private = {}
      @fts_public = {}
      @private = Hash.new { |hh, k| hh[k] = [] }
      @posts_md5 = []
      @live_rooms_posts = {}
      @max_id = Hash.new(0)
      @in_count = Hash.new(0)
      @shape_in = new_shape
      @ledger = Ledger.new(keep: @keep, pseud_any: @pseud_any, scan_columns: Ledger.scan_columns(@structure))
      each_block(io) do |table, cols, lines|
        idx = cols.each_with_index.to_h
        lines.each do |line|
          if cols.first == "id" && (i = line.index("\t") || line.length)
            id = line[0, i].to_i
            @max_id[table] = id if id > @max_id[table]
          end
          take_row(table, idx, line)
        end
      end
      @canary.each do |table, (cols, lines)|
        idx = cols.each_with_index.to_h
        lines.each do |line|
          if idx.key?("id") && (id = line.split("\t", -1)[idx["id"]]).match?(/\A[0-9]+\z/) && id.to_i <= @max_id[table]
            refuse("a canary row in #{table} has id #{id}, not above production's largest (#{@max_id[table]})",
                   "plant the canaries with verify phase=canaries, which starts every sequence at 2,000,000,000")
          end
          take_row(table, idx, line)
        end
      end
      build_maps
      log.puts "[anon] ledger: #{@ledger.build} entries"
      @ledger.probe
      File.open(@ledger_out, "w") { |o| @ledger.entries.each { |v, ks| ks.each { o.puts([it, v].to_json) } } } if @ledger_out
      @shape_input = @shape_in.metrics
      @shape_in = nil
    end

    def take_row(table, idx, line)
      @in_count[table] += 1
      @shape_in.count(table)
      f = line.split("\t", -1) if @shape_in.need?(table) || @ledger.need?(table)
      @shape_in.feed(table, idx, f) if @shape_in.need?(table)
      @ledger.feed(table, idx, f) if @ledger.need?(table)
      harvest_row(table, idx, line)
    end

    def harvest_row(table, idx, line)
      case table
      when "fourier_tag_sources"
        f = line.split("\t", -1)
        tag = dec(f[idx["tag"]])
        @shape_in.fts(f[idx["public"]] == "t")
        if f[idx["public"]] == "f"
          @fts_private[tag] = true
          @private[f[idx["post_id"]].to_i] << -tag
        else
          @fts_public[tag] = true
        end
        @tagsrc[tag] = true if tag.downcase.match?(@pseud_any)
      when "posts"
        f = line.split("\t", -1)
        @posts_md5 << dec(f[idx["md5"]])
        dec(f[idx["tag_string"]]).to_s.split(/ /).each { |t| @tagsrc[t] = true if t.downcase.match?(@pseud_any) }
        arr_parse(dec(f[idx["room_ids"]]))&.each { @live_rooms_posts[it] = true unless it.nil? }
      when "post_versions"
        f = line.split("\t", -1)
        (arr_parse(dec(f[idx["added_tags"]])).to_a + arr_parse(dec(f[idx["removed_tags"]])).to_a).each { |t| @tagsrc[t] = true if t&.downcase&.match?(@pseud_any) }
      else
        want = HARVEST[table] or return
        f = line.split("\t", -1)
        @h[table] << want.to_h { |c| [c, idx.key?(c) ? dec(f[idx[c]]) : (refuse("#{table}.#{c} is not in the copy", "the copy is not at this checkout's schema"))] }
      end
    end

    def qtokens(p) = p.to_s.split(/\s+/).reject { |w| w.empty? || w.match?(/[*?]/) }.map { it.sub(/\A[-~]+/, "") }

    def build_maps
      head = @h["schema_migrations"].map { it["version"] }.max
      refuse("the copy is at migration #{head.inspect}, this checkout expects #{@expected_head}", "restore a copy taken at the same migration as this checkout") unless head == @expected_head
      refuse("this copy is already anonymized", "restore a fresh copy") if @h["ar_internal_metadata"].any? { it["key"] == "anonymized_for_dev" }

      users = @h["users"]
      galleries = @h["creator_galleries"]
      @gallery_by_id = galleries.to_h { [it["id"], it] }

      mxid_src = (galleries.map { it["matrix_id"] } +
                  galleries.map { it["matrix_contact"] }.select { it.to_s.match?(/\A@[^:\s]+:\S+\z/) } +
                  @h["fourier_post_creators"].map { it["mxid"] } +
                  @h["matrix_media"].map { it["uploader"] }.reject { it.nil? || it.empty? } +
                  @h["fourier_generation_metadata"].map { it["poster"] }.select { it.to_s.start_with?("@") } +
                  users.map { it["matrix_id"] }).compact.uniq

      # Every string that names a tag (anon_tagname_src).
      src = @tagsrc
      add = ->(n) { src[n] = true unless n.nil? || n.empty? }
      @h["tags"].each { add[it["name"]] }
      @h["tag_versions"].each { add[it["name"]] }
      (@h["tag_aliases"] + @h["tag_implications"]).each do |r|
        add[r["antecedent_name"]]
        add[r["consequent_name"]]
      end
      (@h["artists"] + @h["artist_versions"]).each do |r|
        add[r["name"]]
        add[r["group_name"]]
        arr_parse(r["other_names"])&.each(&add)
      end
      (@h["wiki_pages"] + @h["wiki_page_versions"]).each do |r|
        add[r["title"]]
        arr_parse(r["other_names"])&.each(&add)
      end
      (@h["artist_claims"] + @h["character_claims"] + @h["creator_tag_releases"]).each { add[it["tag_name"]] }
      @h["tag_grants"].each { add[it["tag"]] }
      (@h["landing_categories"] + @h["bulk_update_requests"]).each { arr_parse(it["tags"])&.each(&add) }
      @h["bulk_update_requests"].each { qtokens(it["script"]).each(&add) }
      @h["saved_searches"].each { qtokens(it["query"]).each(&add) }
      users.each do |r|
        qtokens(r["favorite_tags"]).each(&add)
        qtokens(r["blacklisted_tags"]).each(&add)
      end
      src.delete("")

      # Person names (anon_name_src).
      names = users.map { [it["name"].downcase, "user"] }
      @h["user_name_change_requests"].each do |r|
        names << [r["original_name"]&.downcase, "rename"]
        names << [r["desired_name"]&.downcase, "rename"]
      end
      galleries.each { names << [it["slug"]&.downcase, "slug"] }
      @h["character_claims"].each { names << [it["creator_slug"].downcase, "slug"] if it["creator_slug"] }
      mxid_src.each { |v| names << [v[/\A@([^:]+):/, 1].downcase, "mxid"] if v.match?(/\A@[^:]+:/) }
      src.each_key { |n| (m = n.downcase.match(@pseud)) && (names << [m[2], "tag"]) }
      jail_re = /\Atroll jail: (?:moderator (\S+), from the post page|(\S+) banished a tag, from the review queue|(\S+) (?:tagged a deleted post|deleted a post tagged) \S+)\z/
      reasons = @h["mod_actions"].select { [42, 1114].include?(it["category"].to_i) }.filter_map { it["description"].to_s[/\A(?:deleted|jailed) post #[0-9]+, reason: (.*)\z/m, 1] } +
        @h["post_flags"].map { it["reason"] }.select { it.to_s.start_with?("troll jail: ") }
      reasons.each { |r| (m = r.match(jail_re)) && (names << [(m[1] || m[2] || m[3]).downcase, "jail"]) }

      if names.any? { |n, s| !%w[user rename].include?(s) && n.to_s.match?(/\Auser_[0-9]+\z/) }
        refuse("a Matrix localpart, gallery slug or creator tag suffix has the deleted-user shape user_<n>, which the pseudonyms use", "rename the pseudonym scheme before running")
      end
      %w[matrix_id slug].each do |c|
        vals = galleries.filter_map { it[c]&.downcase }
        refuse("two creator galleries differ only by letter case in matrix_id or slug", "merge or fix them on production first") if vals.uniq.size != vals.size
      end

      @namemap = {}
      users.each do |u|
        r = u["name"].downcase
        @namemap[r] = "user_#{u["id"]}" unless @keep.include?(r) || user_shaped?(u["name"])
      end
      rest = names.map(&:first).compact.reject(&:empty?).uniq.reject { |r| @keep.include?(r) || r.match?(/\Auser_[0-9]+\z/) || @namemap.key?(r) }
      rest.sort_by { h("name:#{it}") }.each_with_index { |r, i| @namemap[r] = "creator_#{i + 1}" }

      fakes = @namemap.values
      refuse("a real name already has the shape of a pseudonym (creator_<n> or user_<n>)", "change the creator_ pseudonym prefix in both anonymizers") if fakes.any? { @namemap.key?(it) }
      refuse("a pseudonym equals a kept service-account name", "change the pseudonym prefix") if fakes.any? { @keep.include?(it) }
      by_lower = users.group_by { it["name"].downcase }
      if users.any? { |a| @namemap.key?(a["name"].downcase) && by_lower.fetch("user_#{a["id"]}", []).any? { it["id"] != a["id"] } }
        refuse("an account already holds the name user_<id> of another account", "inspect users whose name matches user_<n> with a different id")
      end

      # Tag map.
      localparts = (galleries.map { it["slug"]&.downcase } + @h["character_claims"].filter_map { it["creator_slug"]&.downcase } +
                    mxid_src.filter_map { it[/\A@([^:]+):/, 1]&.downcase }).compact.uniq
      @tagmap = {}
      kinds = Hash.new(0)
      quarantined = @h["tag_quarantines"].select { it["state"] == "banished" }.map { it["tag_id"] }
      tag_by_id = @h["tags"].to_h { [it["id"], it] }
      banished = quarantined.filter_map { tag_by_id[it]&.fetch("name") }
      banished.uniq.sort_by { h("banished:#{it}") }.each_with_index do |t, i|
        @tagmap[t] = "banished_#{i + 1}"
        kinds["banished"] += 1
      end

      shared = @fts_public.dup
      @h["tags"].each { shared[it["name"]] = true if it["post_count"].to_i != 0 }
      (@h["tag_aliases"] + @h["tag_implications"]).each do |r|
        shared[r["antecedent_name"]] = true
        shared[r["consequent_name"]] = true
      end
      @h["wiki_pages"].each { shared[it["title"]] = true }
      priv = @fts_private.keys.reject { shared.key?(it) || @tagmap.key?(it) }
      priv.sort_by { h("private:#{it}") }.each_with_index do |t, i|
        @tagmap[t] = "private_tag_#{i + 1}"
        kinds["private"] += 1
      end

      src.each_key do |n|
        next if @tagmap.key?(n)
        (m = n.downcase.match(@pseud)) or next
        (fake = @namemap[m[2]]) or next
        @tagmap[n] = m[1] + fake
        kinds["prefixed"] += 1
      end

      claimed = @h["character_claims"].to_h { [it["tag_name"], true] }
      chars = @h["tags"].select { it["category"].to_i == 4 }.to_h { [it["name"], true] }
      src.each_key do |n|
        next if @tagmap.key?(n)
        (m = n.match(/\A([a-z0-9][^()]*)_\(([^()]+)\)\z/m)) or next
        lp = m[2].downcase
        ((fake = @namemap[lp]) && localparts.include?(lp) && (claimed[n] || chars[n])) or next
        @tagmap[n] = m[1].gsub(/(?<![a-z0-9])#{Regexp.escape(lp)}(?![a-z0-9])/i, fake) + "_(#{fake})"
        kinds["oc"] += 1
      end

      refuse("a pseudonymized tag name equals an existing tag name", "change the pseudonym prefixes in both anonymizers") if @tagmap.values.any? { src.key?(it) }
      kinds.sort.each { |k, n| log.puts "[anon] tag map: #{n} #{k}" }
      log.puts "[anon] names: #{@namemap.size} mapped (#{@namemap.values.count { it.start_with?("user_") }} current accounts)"

      @poolmap = @h["pools"].sort_by { [it["name"].to_s.downcase, it["id"].to_i] }.each_with_object({}) { |p, m| m[p["name"].to_s.downcase] ||= "pool_#{p["id"]}" }
      @favgroupmap = @h["favorite_groups"].sort_by { [it["name"].to_s.downcase, it["id"].to_i] }.each_with_object({}) { |p, m| m[p["name"].to_s.downcase] ||= "group_#{p["id"]}" }
      labels = @h["saved_searches"].flat_map { arr_parse(it["labels"]).to_a }.compact.map(&:downcase).uniq
      @labelmap = labels.sort_by { h("label:#{it}") }.each_with_index.to_h { |l, i| [l, "label_#{i + 1}"] }

      # Row drops (step 6).
      md5s = @posts_md5.compact.to_h { [it, true] }
      @posts_md5 = nil
      pinned = @h["post_replacements"].flat_map { [it["media_asset_id"], it["old_media_asset_id"]] }.compact.to_h { [it.to_i, true] }
      @dead_assets = {}
      @live_assets = {}
      @h["media_assets"].each do |a|
        id = a["id"].to_i
        (md5s.key?(a["md5"]) || pinned.key?(id)) ? @live_assets[id] = true : @dead_assets[id] = true
      end
      dead_uploads = @h["upload_media_assets"].select { @dead_assets.key?(it["media_asset_id"].to_i) }.map { it["upload_id"].to_i }.uniq
      kept_uploads = @h["upload_media_assets"].reject { @dead_assets.key?(it["media_asset_id"].to_i) }.to_h { [it["upload_id"].to_i, true] }
      @drop_uploads = dead_uploads.reject { kept_uploads.key?(it) }.to_h { [it, true] }
      @post_mxcs = @h["post_mxcs"].filter_map { it["mxc"] }.to_h { [it, true] }
      @live_rooms = @live_rooms_posts.dup
      @h["matrix_media"].each { |m| arr_parse(m["room_ids"])&.each { @live_rooms[it] = true unless it.nil? } if @post_mxcs.key?(m["mxc"]) }
      @md5s = md5s

      # The dev logins.
      alive = users.reject { it["is_deleted"] == "t" }
      top = alive.reject { @keep.include?(it["name"].downcase) }.min_by { [-it["level"].to_i, it["id"].to_i] }
      @devusers = ([top] + alive.select { @keep.include?(it["name"].downcase) }).compact.to_h { [it["id"], it] }
      @h = nil
    end

    # ======================================================================
    # PASS 2: rewrite
    # ======================================================================
    # Columns each table's rule writes (checked against the classification).
    REWRITES = {
      "affiliate_programs" => %w[notes],
      "ar_internal_metadata" => %w[value],
      "artist_claims" => %w[tag_name note],
      "artist_commentaries" => %w[original_title original_description translated_title translated_description],
      "artist_commentary_versions" => %w[original_title original_description translated_title translated_description],
      "artist_urls" => %w[url],
      "artist_versions" => %w[name group_name other_names urls],
      "artists" => %w[name group_name other_names],
      "bans" => %w[reason],
      "bulk_update_requests" => %w[script tags results reason],
      "character_claims" => %w[tag_name creator_slug note],
      "comments" => %w[body],
      "creator_galleries" => %w[slug matrix_id matrix_contact title bio settings claim_code_digest],
      "creator_gallery_harmonics" => %w[url title subtitle staff_hidden_reason],
      "creator_gallery_messages" => %w[body],
      "creator_gallery_presets" => %w[name],
      "creator_groups" => %w[name],
      "creator_harmonic_removals" => %w[url reason],
      "creator_claim_requests" => %w[note],
      "creator_join_requests" => %w[note],
      "creator_tag_releases" => %w[tag_name note],
      "dmails" => %w[title body],
      "email_addresses" => %w[address normalized_address],
      "favorite_groups" => %w[name],
      "forum_posts" => %w[body],
      "forum_topics" => %w[title],
      "fourier_generation_metadata" => %w[poster fields],
      "fourier_post_creators" => %w[mxid],
      "fourier_tag_sources" => %w[tag],
      "landing_categories" => %w[label tags],
      "landing_settings" => %w[label],
      "matrix_media" => %w[mxc uploader],
      "matrix_rooms" => %w[room_id],
      "media_metadata" => %w[metadata],
      "mod_actions" => %w[description],
      "moderation_reports" => %w[reason],
      "modulation_settings" => %w[random_trails],
      "news_updates" => %w[message],
      "note_versions" => %w[body],
      "notes" => %w[body],
      "pool_versions" => %w[name description],
      "pools" => %w[name description],
      "post_appeals" => %w[reason],
      "post_disapprovals" => %w[message],
      "post_flags" => %w[reason],
      "post_mxcs" => %w[mxc],
      "post_replacements" => %w[original_url replacement_url],
      "post_versions" => %w[source tags added_tags removed_tags],
      "posts" => %w[source tag_string],
      "saved_searches" => %w[query labels],
      "tag_aliases" => %w[antecedent_name consequent_name reason],
      "tag_grants" => %w[tag],
      "tag_implications" => %w[antecedent_name consequent_name reason],
      "tag_quarantines" => %w[note],
      "tag_versions" => %w[name],
      "tags" => %w[name words],
      "upload_media_assets" => %w[source_url error page_url],
      "uploads" => %w[source referer_url error],
      "user_feedback" => %w[body],
      "user_name_change_requests" => %w[original_name desired_name],
      "users" => %w[name favorite_tags blacklisted_tags time_zone bcrypt_password_hash custom_style last_ip_addr totp_secret backup_codes matrix_id matrix_standing],
      "wiki_page_versions" => %w[title body other_names],
      "wiki_pages" => %w[title body other_names],
    }.freeze

    # One rule per table: given the row as a column => decoded-value accessor,
    # write the new values, or return :drop.
    def rewrite(table, r)
      case table
      when "affiliate_programs" then r["notes"] = fill(r["notes"], "Affiliate notes #{r["id"]}")
      when "ar_internal_metadata"
        if r["key"] == "environment"
          r["value"] = "development"
          r["updated_at"] = @now
        end
      when "artist_claims" then r["tag_name"] = tm(r["tag_name"])
                                r["note"] = fill(r["note"], "Claim note #{r["id"]}")
      when "artist_commentaries", "artist_commentary_versions"
        pid = r["post_id"]
        r["original_title"] = fill(r["original_title"], "Commentary title #{pid}")
        r["original_description"] = fill(r["original_description"], "Commentary #{pid}")
        r["translated_title"] = fill(r["translated_title"], "Commentary title #{pid}")
        r["translated_description"] = fill(r["translated_description"], "Commentary #{pid}")
      when "artist_urls" then r["url"] = "https://source.invalid/artist/#{r["artist_id"]}/#{r["id"]}"
      when "artists", "artist_versions"
        name, group = r["name"], r["group_name"]
        r["name"] = tm(name)
        if !group.nil? && @tagmap.key?(group) then r["group_name"] = tm(group)
        elsif !name.nil? && @tagmap.key?(name) then r["group_name"] = ""
        else r["group_name"] = group
        end
        r["other_names"] = "{}"
        r["urls"] = "{}" if table == "artist_versions"
      when "bans" then r["reason"] = fill(r["reason"], "Ban reason #{r["id"]}")
      when "bulk_update_requests"
        r["script"] = qstr(r["script"])
        r["tags"] = arr_emit(arr_parse(r["tags"]).to_a.map { tm(it) }.uniq.sort_by { [it.nil? ? 1 : 0, it.to_s.b] })
        r["results"] = "[]"
        r["reason"] = fill(r["reason"], "BUR reason #{r["id"]}")
      when "character_claims"
        r["tag_name"] = tm(r["tag_name"])
        r["creator_slug"] = nm(r["creator_slug"])
        r["note"] = fill(r["note"], "Claim note #{r["id"]}")
      when "comments" then r["body"] = fill(r["body"], "Comment #{r["id"]}")
      when "creator_galleries"
        slug, mid, mc, title = r["slug"], r["matrix_id"], r["matrix_contact"], r["title"]
        r["slug"] = nm(slug)
        r["matrix_id"] = mx(mid)
        if mc == "" then r["matrix_contact"] = ""
        elsif !mc.nil? && !mid.nil? && mc.downcase == mid.downcase then r["matrix_contact"] = mx(mid)
        elsif mc.to_s.match?(/\A@[^:\s]+:\S+\z/) then r["matrix_contact"] = mx(mc)
        else r["matrix_contact"] = ""
        end
        r["title"] = (title == "") ? "" : "Gallery #{nm(slug)}"
        r["bio"] = fill(r["bio"], "Creator bio #{r["id"]}")
        r["settings"] = "{}"
        r["claim_code_digest"] = nil
        r["claim_code_expires_at"] = nil
      when "creator_gallery_messages" then r["body"] = fill(r["body"], "Gallery message #{r["id"]}")
      when "creator_gallery_presets" then r["name"] = "Preset #{r["id"]}"
      when "creator_gallery_harmonics"
        id = r["id"]
        r["url"] = "https://example.invalid/harmonic-#{id}"
        r["title"] = fill(r["title"], "Harmonic #{id}")&.slice(0, 48)
        r["subtitle"] = fill(r["subtitle"], "Harmonic subtitle #{id}")&.slice(0, 80)
        r["staff_hidden_reason"] = fill(r["staff_hidden_reason"], "Hide reason #{id}")
      when "creator_groups" then r["name"] = group_name(r)
      when "creator_harmonic_removals"
        r["url"] = "https://example.invalid/removal-#{r["id"]}"
        r["reason"] = fill(r["reason"], "Removal reason #{r["id"]}")
      when "creator_join_requests" then r["note"] = fill(r["note"], "Join request note #{r["id"]}")
      when "creator_claim_requests" then r["note"] = fill(r["note"], "Claim request note #{r["id"]}")
      when "creator_tag_releases" then r["tag_name"] = tm(r["tag_name"])
                                       r["note"] = fill(r["note"], "Release note #{r["id"]}")
      when "dmails" then r["title"] = fill(r["title"], "Message #{r["id"]}")
                         r["body"] = fill(r["body"], "Message body #{r["id"]}")
      when "email_addresses"
        a = "u#{r["user_id"]}@example.invalid"
        r["address"] = a
        r["normalized_address"] = a
        r["is_deliverable"] = "f"
        r["is_verified"] = "f"
      when "favorite_groups" then r["name"] = "group_#{r["id"]}"
      when "forum_posts"
        body = r["body"]
        if body&.match?(/\A\[bur:[0-9]+\]/) then r["body"] = "#{body[/\A\[bur:[0-9]+\]/]}\n\n#{fill(body, "Forum post #{r["id"]}")}"
        else r["body"] = fill(body, "Forum post #{r["id"]}")
        end
      when "forum_topics" then r["title"] = (r["title"] == "Retired tag aliases & implications") ? r["title"] : "Topic #{r["id"]}"
      when "fourier_generation_metadata"
        md5, raw = r["md5"], r["raw_md5"]
        return :drop unless @md5s.key?(md5) || (!raw.nil? && @md5s.key?(raw))

        r["poster"] = poster(r["poster"])
        r["fields"] = genfields(r["fields"])
      when "fourier_post_creators" then r["mxid"] = mx(r["mxid"])
      when "landing_categories"
        r["tags"] = arr_emit(tm_arr(arr_parse(r["tags"])))
        r["label"] = "Row #{r["id"]}" if names_in?(r["label"])
      when "landing_settings" then r["label"] = "Row #{r["id"]}" if names_in?(r["label"])
      when "matrix_media"
        return :drop unless @post_mxcs.key?(r["mxc"])

        r["mxc"] = mxc(r["mxc"])
        r["uploader"] = mx(r["uploader"])
      when "matrix_placement_cursors" then r["position"] = "0"
                                           r["lap_started_at"] = nil
      when "matrix_rooms"
        return :drop unless @live_rooms.key?(r["id"])

        r["room_id"] = room(r["room_id"])
      when "media_assets" then return :drop if @dead_assets.key?(r["id"].to_i)
      when "media_metadata"
        return :drop if @dead_assets.key?(r["media_asset_id"].to_i)

        r["metadata"] = meta(r["metadata"])
      when "ai_tags" then return :drop unless @live_assets.key?(r["media_asset_id"].to_i)
      when "mod_actions" then r["description"] = mod_description(r)
      when "moderation_reports" then r["reason"] = fill(r["reason"], "Report reason #{r["id"]}")
      when "modulation_settings" then r["random_trails"] = "{}"
      when "news_updates" then r["message"] = fill(r["message"], "News #{r["id"]}")
      when "notes" then r["body"] = fill(r["body"], "Note #{r["id"]}")
      when "note_versions" then r["body"] = fill(r["body"], "Note #{r["note_id"]}")
      when "pools" then r["name"] = "pool_#{r["id"]}"
                        r["description"] = fill(r["description"], "Pool #{r["id"]}")
      when "pool_versions"
        r["name"] = r["name"].nil? ? nil : "pool_#{r["pool_id"]}"
        r["description"] = fill(r["description"], "Pool #{r["pool_id"]}")
      when "post_appeals" then r["reason"] = fill(r["reason"], "Appeal reason #{r["id"]}")
      when "post_disapprovals" then r["message"] = fill(r["message"], "Disapproval message #{r["id"]}")
      when "post_flags"
        reason = r["reason"]
        if reason == "Unapproved in three days" || reason.to_s.start_with?("Unapproved in three days after returning to moderation queue") then r["reason"] = reason
        elsif reason.to_s.start_with?("troll jail") then r["reason"] = jail_reason(reason)
        else r["reason"] = "flag reason redacted"
        end
      when "post_mxcs" then r["mxc"] = mxc(r["mxc"])
      when "post_room_links"
        rid = r["matrix_room_id"]
        # NULL NOT IN (empty set) is true in SQL: with no live room, every link goes.
        return :drop if rid.nil? ? @live_rooms.empty? : !@live_rooms.key?(rid)
      when "post_replacements" then r["original_url"] = url(r["original_url"])
                                    r["replacement_url"] = url(r["replacement_url"])
      when "posts" then r["tag_string"] = tm_tagstr(r["tag_string"])
                        r["source"] = url(r["source"])
      when "post_versions"
        drop = @private[r["post_id"].to_i]
        drop = nil if drop.empty?
        r["tags"] = tm_tagstr(r["tags"], drop)
        r["added_tags"] = arr_emit(tm_arr(arr_parse(r["added_tags"]), drop) || nil)
        r["removed_tags"] = arr_emit(tm_arr(arr_parse(r["removed_tags"]), drop) || nil)
        r["source"] = url(r["source"])
      when "saved_searches"
        r["query"] = qstr(r["query"])
        r["labels"] = arr_emit(arr_parse(r["labels"]).to_a.map { |l| @labelmap[l.to_s.downcase] || "label_0" })
      when "tag_aliases", "tag_implications"
        r["antecedent_name"] = tm(r["antecedent_name"])
        r["consequent_name"] = tm(r["consequent_name"])
        r["reason"] = fill(r["reason"], "#{(table == "tag_aliases") ? "Alias" : "Implication"} reason #{r["id"]}")
      when "tag_grants" then r["tag"] = tm(r["tag"])
      when "tag_quarantines" then r["note"] = fill(r["note"], "Quarantine note #{r["id"]}")
      when "tag_versions" then r["name"] = tm(r["name"])
      when "tags"
        if (fake = @tagmap[r["name"]])
          r["name"] = fake
          r["words"] = arr_emit(words(fake))
        end
      when "upload_media_assets"
        return :drop if @dead_assets.key?(r["media_asset_id"].to_i)

        r["source_url"] = url(r["source_url"])
        r["page_url"] = url(r["page_url"])
        r["error"] = nil
      when "uploads"
        return :drop if @drop_uploads.key?(r["id"].to_i)

        r["source"] = url(r["source"])
        r["referer_url"] = url(r["referer_url"])
        r["error"] = nil
      when "user_feedback" then r["body"] = fill(r["body"], "Feedback #{r["id"]}")
      when "user_name_change_requests" then r["original_name"] = nm(r["original_name"])
                                            r["desired_name"] = nm(r["desired_name"])
      when "users" then rewrite_user(r)
      when "wiki_pages", "wiki_page_versions"
        r["title"] = tm(r["title"])
        r["body"] = fill(r["body"], "Wiki page #{(table == "wiki_pages") ? r["id"] : r["wiki_page_id"]}")
        r["other_names"] = "{}"
      end
      nil
    end

    def names_in?(label) = !label.nil? && label.downcase.split(/[^a-z0-9_.=-]+/).any? { @namemap.key?(it) }

    def group_name(r)
      id = r["id"]
      g = @gallery_by_id[r["creator_gallery_id"]]
      name = r["name"].to_s
      mid = g && g["matrix_id"]
      lp = (mid && (m = mid.match(/\A@([^:]+):(.+)\z/m)) && m[2].downcase == @server) ? m[1].downcase : nil
      prefix = @matrix_prefixes.find { name.start_with?(it) }
      return "group_#{id}" unless prefix && lp

      head = "#{prefix}#{lp}_"
      tail = (name.start_with?(head) && name[head.length..].match?(/\Atier_[0-9]+\z/)) ? name[head.length..] : "group_#{id}"
      "#{prefix}#{nm(lp)}_#{tail}"
    end

    def mod_description(r)
      cat = r["category"].to_i
      desc = r["description"].to_s
      if cat == 42 && (m = desc.match(/\Adeleted post #([0-9]+), reason: (.*)\z/m))
        "deleted post ##{m[1]}, reason: #{del_reason(m[2])}"
      elsif cat == 1114 && (m = desc.match(/\Ajailed post #([0-9]+), reason: (.*)\z/m))
        "jailed post ##{m[1]}, reason: #{del_reason(m[2])}"
      else
        (@rules[:modcat][cat] || "category #{cat}") + (r["subject_id"].nil? ? "" : " #{r["subject_type"] || "record"} ##{r["subject_id"]}")
      end
    end

    def rewrite_user(r)
      name = r["name"]
      r["name"] = (@keep.include?(name.downcase) || user_shaped?(name)) ? name : "user_#{r["id"]}"
      pw = @devusers.key?(r["id"]) ? @devpw : OpenSSL::Random.random_bytes(24).unpack1("H*")
      r["bcrypt_password_hash"] = BCrypt::Engine.hash_secret(Digest::SHA1.hexdigest("choujin-steiner--#{pw}--"), BCrypt::Engine.generate_salt(10))
      r["totp_secret"] = nil
      r["backup_codes"] = nil
      r["matrix_id"] = mx(r["matrix_id"])
      r["matrix_standing"] = nil
      r["last_ip_addr"] = nil
      r["custom_style"] = nil
      r["time_zone"] = "Eastern Time (US & Canada)"
      r["favorite_tags"] = qstr(r["favorite_tags"])
      r["blacklisted_tags"] = qstr(r["blacklisted_tags"])
      @devlogins << [r["name"], r["level"].to_i, r["id"].to_i] if @devusers.key?(r["id"])
    end

    class Row
      def initialize(cols, fields)
        @cols = cols
        @f = fields
        @dirty = {}
      end

      def [](c) = @dirty.key?(c) ? @dirty[c] : AnonStream.dec(@f[@cols.fetch(c)])

      def []=(c, v)
        @cols.fetch(c)
        @dirty[c] = v
      end

      def line
        @dirty.each { |c, v| @f[@cols[c]] = AnonStream.enc(v) }
        @f.join("\t")
      end
    end

    def pass2(io, out)
      @now = Time.now.utc.strftime("%Y-%m-%d %H:%M:%S.%6N")
      @out_count = Hash.new(0)
      @devlogins = []
      @shape_out = new_shape
      @canary_keys = []
      seen = {}
      each_block(io, out) do |table, cols, lines|
        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        seen[table] = true
        idx = cols.each_with_index.to_h
        missing = REWRITES.fetch(table, []).reject { idx.key?(it) }
        refuse("#{table} has no column #{missing.join(", ")} in the copy", "the copy is not at this checkout's schema") if missing.any?
        n_in = 0
        kind = block_kind(table, idx, cols)
        lines.each do |line|
          n_in += 1
          emit_row(table, kind, idx, line, out)
        end
        if (canary = @canary[table])
          ccols, clines = canary
          order = cols.map { ccols.index(it) }
          key = idx.key?("id") ? "id" : cols.first
          clines.each do |line|
            n_in += 1
            f = line.split("\t", -1)
            emitted = emit_row(table, kind, idx, order.map { f[it] }.join("\t"), out) or next

            @canary_keys << { "tbl" => table, "keycol" => key, "val" => dec(emitted.split("\t", -1)[idx[key]]) }
          end
        end
        if table == "ar_internal_metadata"
          line = ["anonymized_for_dev", Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ"), @now, @now].join("\t")
          out << line << "\n"
          @out_count[table] += 1
          @shape_out.count(table)
        end
        log.puts format("[stream] %s in=%d out=%d %.1fs", table, n_in, @out_count[table], Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0)
      end
      unseen = @canary.keys - seen.keys
      refuse("the dump has no block for canary table(s) #{unseen.join(", ")}", "pass 2 reads the whole dump; canaries for a table the dump lacks cannot be checked") if unseen.any?
      @shape_output = @shape_out.metrics
      @devlogins.sort_by { |_, level, id| [-level, id] }.each { |n, l, _| log.puts "[anon] dev login: #{n} (level #{l})" }
      log.puts "[anon] dev password for those logins (stored nowhere in the database): #{@devpw}"
    end

    # How pass 2 treats every row of a table, decided once per block.
    def block_kind(table, idx, cols)
      return :purge if @purge.include?(table)
      return ((idx["public"] == cols.size - 1) ? :fts_last : :fts) if table == "fourier_tag_sources"

      ROW_RULES.include?(table) ? :rule : :plain
    end

    # One row of pass 2, production or canary: rewritten or dropped, then
    # written and counted for shape(output). Returns the line written, or nil.
    def emit_row(table, kind, idx, line, out)
      f = nil
      case kind
      when :purge then return
      when :fts_last, :fts
        return unless (kind == :fts_last) ? line.end_with?("\tt") : (line.split("\t", -1)[idx["public"]] == "t")

        f = line.split("\t", -1)
        if (fake = @tagmap[dec(f[idx["tag"]])])
          f[idx["tag"]] = enc(fake)
          line = f.join("\t")
        end
        @shape_out.fts(true)
      when :rule
        orig = line.split("\t", -1)
        row = Row.new(idx, orig.dup)
        return if rewrite(table, row) == :drop

        assert_rewritten(table, idx, orig, row)
        line = row.line
      end
      @ledger.check(table, idx, line, f)
      out << line << "\n"
      @out_count[table] += 1
      @shape_out.count(table)
      @shape_out.feed(table, idx, line.split("\t", -1)) if @shape_out.need?(table)
      line
    end

    # verify phase=after's ledger checks, on the row about to be written.
    def assert_rewritten(table, idx, orig, row)
      case table
      when "users"
        return unless row["bcrypt_password_hash"] == dec(orig[idx["bcrypt_password_hash"]])

        refuse("users: an account kept its original password hash", "rewrite_user must hash a fresh password for every account")
      when "post_versions"
        priv = @private.fetch(row["post_id"].to_i, nil)
        return if priv.nil? || priv.empty?

        kept = row["tags"].to_s.split(/ /) + arr_parse(row["added_tags"]).to_a + arr_parse(row["removed_tags"]).to_a
        return unless kept.intersect?(priv)

        refuse("post_versions: a version still carries a creator-private tag of its post", "the post_versions rule must drop the post's private tags")
      end
    end

    def report
      { "canary_rows" => @canary_keys, "shape_input" => @shape_input, "shape_output" => @shape_output }
    end

    ROW_RULES = (REWRITES.keys + %w[matrix_placement_cursors media_assets ai_tags post_room_links]).freeze

    # Yields each COPY block of a pg_restore/pg_dump data stream as
    # (table, columns, line enumerator). Lines outside COPY blocks are copied
    # to out (when given) unchanged.
    def each_block(io, out = nil)
      io.each_line(chomp: true) do |line|
        if (m = line.match(/\ACOPY (\S+) \((.*)\) FROM stdin;\z/))
          table = m[1]
          refuse("a COPY into #{table}, which is not a public table", "the dump holds only the booru's public schema") unless table.start_with?("public.")
          table = table.delete_prefix("public.").delete('"')
          cols = m[2].split(", ").map { it.delete('"') }
          known = @structure[table] or refuse("the copy has a table #{table} that structure.sql does not", "the copy is not at this checkout's schema")
          refuse("#{table}'s columns differ from structure.sql", "the copy is not at this checkout's schema") unless cols.sort == known.keys.sort
          out << line << "\n" if out
          rows = Enumerator.new do |y|
            while (l = io.gets)
              l.chomp!("\n") # rubocop:disable Style/RedundantArgument -- explicit: a COPY line ends in LF, and only LF is its terminator
              break if l == "\\."
              y << l
            end
          end
          yield table, cols, rows
          out << "\\.\n" if out
        elsif out
          out << line << "\n"
        end
      end
    end
  end

  def main(argv)
    opts = {}
    report = nil
    pass1 = "/dev/fd/3"
    OptionParser.new do |o|
      o.on("--cfg FILE") { opts[:cfg] = JSON.parse(File.read(it)) }
      o.on("--expected-head V") { opts[:expected_head] = it }
      o.on("--canary FILE") { opts[:canary] = it }
      o.on("--report FILE") { report = it }
      o.on("--test-key HEX") { opts[:test_key] = it }
      o.on("--ledger-out FILE") { opts[:ledger_out] = it }
      o.on("--pass1 PATH") { pass1 = it }
    end.parse!(argv)
    refuse("--cfg and --expected-head are required", "see the header of #{__FILE__}") unless opts[:cfg] && opts[:expected_head]
    run = Run.new(**opts)
    File.exist?(pass1) or refuse("pass 1's input #{pass1} does not exist", "give --pass1 the FIFO or file pass 1's data is fed into, or open fd 3")
    File.open(pass1, "r") { run.pass1(it) }
    out = $stdout
    out.sync = false
    run.pass2($stdin, out)
    out.flush
    File.write(report, "#{JSON.pretty_generate(run.report)}\n") if report
    0
  rescue Refusal => e
    warn "[stream] refused: #{e.message}"
    2
  end
end

# rubocop:enable Rails

exit AnonStream.main(ARGV) if $PROGRAM_NAME == __FILE__
