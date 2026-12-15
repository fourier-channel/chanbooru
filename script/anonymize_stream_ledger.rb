# frozen_string_literal: true

# The ledger scan of script/anonymize_for_dev_verify.sql, done by
# script/anonymize_stream.rb on its own output rows (coordinator #2188 (5)).
#
# In the in-database flow, verify phase=before keeps a ledger of every
# original identity string (names, Matrix ids, creator tags, e-mail
# addresses, IPs, secrets, Discord ids, media ids, room ids, banished names)
# in the raw copy, and phase=after scans every text-like column for them. In
# the streamed flow dev never holds the originals, so the filter builds the
# same ledger in memory in pass 1 and checks every row before it writes it in
# pass 2. A hit refuses the run naming table, column and ledger kind, never
# the value.
#
# Each rule mirrors one statement of the SQL ledger (anon_snapshot.ledger,
# collision, ledger_scan) and of anon_scan's ledger join; the collision
# vocabulary is read from the SQL file itself. script/anonymize_stream_compare
# compares this ledger with the SQL's on the same rows, entry for entry.

module AnonStream
  # rubocop:disable Rails -- plain Ruby, no Rails loaded
  class Ledger
    VERIFY_PATH = File.expand_path("anonymize_for_dev_verify.sql", __dir__)

    # The ledger's tt subquery: every tag-name source.
    TAG_SOURCES = {
      "tags" => %w[name], "tag_versions" => %w[name], "tag_aliases" => %w[antecedent_name consequent_name],
      "artists" => %w[name], "wiki_pages" => %w[title], "artist_claims" => %w[tag_name],
      "creator_tag_releases" => %w[tag_name], "tag_grants" => %w[tag],
    }.freeze
    # The ledger's m subquery: every Matrix-id source.
    MXID_SOURCES = {
      "creator_galleries" => %w[matrix_id matrix_contact], "fourier_post_creators" => %w[mxid],
      "matrix_media" => %w[uploader], "fourier_generation_metadata" => %w[poster], "users" => %w[matrix_id],
    }.freeze
    IP_SOURCES = {
      "users" => %w[last_ip_addr], "user_events" => %w[ip_addr], "user_sessions" => %w[ip_addr], "ip_bans" => %w[ip_addr],
      "ip_geolocations" => %w[ip_addr network], "api_keys" => %w[last_ip_address],
    }.freeze
    SECRET_SOURCES = {
      "api_keys" => %w[key], "signup_tokens" => %w[token], "upgrade_codes" => %w[code], "login_sessions" => %w[login_id session_id],
      "user_events" => %w[session_id], "user_sessions" => %w[session_id], "user_upgrades" => %w[transaction_id],
    }.freeze
    OTHER = {
      "users" => %w[name totp_secret], "user_name_change_requests" => %w[original_name desired_name],
      "creator_galleries" => %w[slug], "character_claims" => %w[creator_slug tag_name], "email_addresses" => %w[address normalized_address],
      "post_mxcs" => %w[mxc], "matrix_media" => %w[mxc], "matrix_rooms" => %w[room_id], "tag_quarantines" => %w[tag_id state],
      "tags" => %w[id category], "landing_categories" => %w[tags], "api_keys" => %w[permitted_ip_addresses],
    }.freeze
    # Columns pass 1 keeps per table (posts.source is reduced to its media id as it is read).
    COLUMNS = [TAG_SOURCES, MXID_SOURCES, IP_SOURCES, SECRET_SOURCES, OTHER].each_with_object({}) do |m, acc|
      m.each { |t, cs| acc[t] = (acc[t] || []) | cs }
    end.freeze

    # anon_scan_cols: text-like columns and arrays of them; inet and cidr are
    # anon_scan's own rule (any value is a finding), not the ledger's.
    TEXT_TYPE = /\A(?:text|character varying(?:\(\d+\))?|character(?:\(\d+\))?|jsonb?|xml|(?:public\.)?citext)(\[\])?\z/
    # Tag strings anon_scan splits on spaces instead of scanning whole.
    TAG_STRINGS = [%w[posts tag_string], %w[post_versions tags]].freeze

    WHOLE_SPLIT = /[\[\](){}<>|,;"'\s]+/
    WORD_SPLIT = /[^a-z0-9]+/
    TRIM = %r{\A[-~.:!?/=+\\]+|[-~.:!?/=+\\]+\z}
    CACHE_LIMIT = 200_000 # distinct values remembered per column

    def self.vocabulary
      sql = File.read(VERIFY_PATH)
      block = sql[/UNION SELECT unnest\(string_to_array\(\n(.*?), ' '\)\)/m, 1] or
        AnonStream.refuse("no collision vocabulary in #{VERIFY_PATH}", "restore the string_to_array list in the ledger's collision table")
      block.scan(/'([^']*)'/).join.split
    end

    # structure: table => { column => type } (AnonStream.load_structure).
    def self.scan_columns(structure)
      out = structure.to_h do |t, cols|
        [t, cols.filter_map do |c, ty|
          (m = ty.match(TEXT_TYPE)) or next
          if TAG_STRINGS.include?([t, c]) then [c, :tagstring]
          elsif m[1] then [c, :array]
          else [c, :text]
          end
        end]
      end
      out.reject { |_, cs| cs.empty? }
    end

    attr_reader :entries

    def initialize(keep:, pseud_any:, scan_columns:)
      @keep = keep.to_h { [it, true] }
      @pseud_any = pseud_any
      @scan = scan_columns
      @rows = Hash.new { |h, k| h[k] = [] }
      @mxc_ids = {}
      @cache = Hash.new { |h, t| h[t] = Hash.new { |hh, c| hh[c] = {} } }
    end

    def need?(table) = table == "posts" || COLUMNS.key?(table)

    def feed(table, idx, f)
      if table == "posts"
        s = AnonStream.dec(f[idx.fetch("source")])
        (id = mxc_id(s)) && (@mxc_ids[id] = true)
        return
      end
      @rows[table] << COLUMNS[table].to_h { [it, AnonStream.dec(f[idx.fetch(it)])] }
    end

    # Builds the ledger (anon_snapshot.ledger_scan) from what pass 1 fed:
    # value => [kinds]. Returns its size.
    def build
      col = ->(t, c) { @rows[t].map { it[c] } }
      sources = ->(map) { map.flat_map { |t, cs| cs.flat_map { col[t, it] } } }
      tagnames = (sources[TAG_SOURCES] + @rows["landing_categories"].flat_map { AnonStream.arr_parse(it["tags"]).to_a }).compact
      mxids = sources[MXID_SOURCES].compact
      local = ->(v) { v.match(/\A@([^:]+):/)&.[](1)&.downcase }
      pse_tags = tagnames.map(&:downcase).grep(@pseud_any)

      raw = Hash.new { |h, k| h[k] = {} }
      add = ->(kind, v) { raw[kind][v] = true unless v.nil? }
      (col["users", "name"] + col["user_name_change_requests", "original_name"] + col["user_name_change_requests", "desired_name"] +
       col["creator_galleries", "slug"] + col["character_claims", "creator_slug"]).compact.map(&:downcase)
        .concat(mxids.map { local[it] }, pse_tags.map { it.sub(@pseud_any, "") })
        .each { |n| add["name", n] unless n.nil? || n.empty? || n.match?(/\Auser_[0-9]+\z/) || @keep.key?(n) }
      mxids.each { |v| add["mxid", v.downcase] if v.match?(/\A@[^:]+:/) && !@keep.key?(local[v]) }
      pse_tags.each { |t| add["creator_tag", t] unless @keep.key?(t.sub(@pseud_any, "")) }
      col["character_claims", "tag_name"].each { add["oc_tag", it&.downcase] }
      @rows["email_addresses"].each do |r|
        add["email", r["address"]&.downcase]
        add["email", r["normalized_address"]&.downcase]
        l = r["address"]&.split("@", 2)&.first.to_s
        add["email_local", l.downcase] if l.length >= 4
      end
      # host(a): the address without its mask
      ips = sources[IP_SOURCES] + @rows["api_keys"].flat_map { AnonStream.arr_parse(it["permitted_ip_addresses"]).to_a }
      ips.compact.each { add["ip", it.split("/", 2).first] }
      sources[SECRET_SOURCES].each { |v| add["secret", v.downcase] unless v.nil? || v.empty? }
      col["users", "totp_secret"].each { add["totp", it&.downcase] }
      col["fourier_generation_metadata", "poster"].each { |p| add["discord_id", p[8..]] if p&.match?(/\Adiscord:[0-9]+\z/) }
      (col["post_mxcs", "mxc"] + col["matrix_media", "mxc"]).each { (id = mxc_id(it)) && (@mxc_ids[id] = true) }
      @mxc_ids.each_key { add["mxc_id", it] }
      col["matrix_rooms", "room_id"].each { add["room", it&.gsub(/\A!+|!+\z/, "")&.downcase] }
      banished = @rows["tag_quarantines"].select { it["state"] == "banished" }.to_h { [it["tag_id"], true] }
      @rows["tags"].each { add["banished", it["name"]] if banished.key?(it["id"]) }

      collision = collision_words(banished)
      @entries = {}
      raw.each do |kind, values|
        values.each_key do |v|
          next if v.length < 3
          next if %w[name email_local].include?(kind) && collision.key?(v)
          next if kind == "name" && v.match?(/\A[0-9]+\z/)

          (@entries[v] ||= []) << kind
        end
      end
      @rows = @mxc_ids = nil
      @entries.sum { |_, ks| ks.size }
    end

    # Refuses unless the scan finds a ledger Matrix id and name planted in
    # text the way verify's after-canary message carries them: a scan that
    # finds nothing must be shown able to find something.
    def probe
      %w[mxid name].each do |kind|
        v = @entries.find { |_, ks| ks.include?(kind) }&.first or
          AnonStream.refuse("the ledger holds no #{kind} entry", "pass 1 fed the ledger nothing: check the users and creator_galleries blocks of the dump")
        next if hits_in("news canary #{v} here", words_banished: false).include?(kind)

        AnonStream.refuse("the ledger scan did not find a #{kind} it holds", "the tokenizer in #{__FILE__} is broken; fix it before any run")
      end
    end

    # Checks one row about to be written; refuses on a ledger hit.
    def check(table, idx, line, f = nil)
      cols = @scan[table] or return

      f ||= line.split("\t", -1)
      cols.each do |c, kind|
        raw = f[idx[c]]
        next if raw == "\\N"

        cache = @cache[table][c]
        wb = table == "tags" && c == "words"
        case kind
        when :text then hits = lookup(cache, raw, wb) { squash(AnonStream.dec(raw)) }
        when :array then hits = AnonStream.arr_parse(AnonStream.dec(raw)).to_a.compact.flat_map { |e| lookup(cache, e, wb) { squash(e) } }
        else hits = AnonStream.dec(raw).split(/ /).reject(&:empty?).flat_map { |e| lookup(cache, e, wb) { e } }
        end
        next if hits.empty?

        AnonStream.refuse("LEAK: #{table}.#{c} holds an original value (ledger: #{hits.uniq.sort.join(", ")})",
                          "fix the rule for #{table}.#{c} in both anonymizers; this database must not be used")
      end
    end

    private

    def mxc_id(m) = m&.match(%r{\Amxc://[^/]+/(.+)\z}m)&.[](1)&.downcase

    # anon_snapshot.collision: words of kept vocabulary a bare name cannot be told from.
    def collision_words(banished)
      oc = @rows["character_claims"].to_h { [it["tag_name"], true] }
      out = {}
      @rows["tags"].each do |t|
        n = t["name"].to_s.downcase
        next if n.match?(@pseud_any)
        next if t["name"].to_s.match?(/_\([^()]+\)\z/) && (t["category"] == "4" || oc.key?(t["name"]))

        out[n] = true
        n.split(WORD_SPLIT).each { out[it] = true } unless banished.key?(t["id"])
      end
      Ledger.vocabulary.each { out[it] = true }
      out.delete("")
      out
    end

    def squash(v) = v.include?(" x x x") ? v.gsub(/( x){2,}/, " x x") : v

    def lookup(cache, key, words_banished)
      cache.fetch(key) do
        cache.clear if cache.size >= CACHE_LIMIT
        cache[key] = hits_in(yield, words_banished: words_banished)
      end
    end

    # anon_scan's ledger join: whole tokens (btrim'd) match every kind, words
    # every kind but banished; nothing banished in tags.words.
    def hits_in(value, words_banished:)
      v = value.downcase
      hits = v.split(WHOLE_SPLIT).flat_map { @entries[it.gsub(TRIM, "")] || [] }
      hits += v.split(WORD_SPLIT).flat_map { (@entries[it] || []) - ["banished"] }
      hits -= ["banished"] if words_banished
      hits.uniq
    end
  end
  # rubocop:enable Rails
end
