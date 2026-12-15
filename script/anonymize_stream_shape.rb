# frozen_string_literal: true

# The shape metrics of script/anonymize_for_dev_verify.sql (pg_temp.anon_shape),
# computed in Ruby over the rows script/anonymize_stream.rb reads (its input,
# in pass 1) and the rows it writes (its output, in pass 2). Coordinator #2151:
# verify phase=stream checks SQL anon_shape() on the loaded database against
# this file's count of the output, and the output against the input, every run.
#
# The metric names and the row-count tables are read from the SQL function
# itself; a metric there with no rule here (or the reverse) refuses the run.
# Each rule below states the SQL it mirrors. Counts only: no value leaves here.

require "digest"

# Plain Ruby, no Rails loaded: the Rails cops' helpers do not exist here.
# rubocop:disable Rails
module AnonStream
  # One side's rows (input or output), reduced to what the metrics read.
  class Shape
    VERIFY_PATH = File.expand_path("anonymize_for_dev_verify.sql", __dir__)

    # Per table, the columns a metric reads. Rows of other tables are counted only.
    COLUMNS = {
      "posts" => %w[id md5 room_ids tag_count tag_count_artist tag_count_character is_deleted tag_string source],
      "media_assets" => %w[id md5],
      "media_metadata" => %w[media_asset_id],
      "upload_media_assets" => %w[upload_id media_asset_id],
      "ai_tags" => %w[media_asset_id],
      "uploads" => %w[id],
      "post_replacements" => %w[media_asset_id old_media_asset_id],
      "matrix_media" => %w[mxc room_ids],
      "post_mxcs" => %w[mxc post_id source],
      "matrix_rooms" => %w[id],
      "post_room_links" => %w[matrix_room_id],
      "fourier_generation_metadata" => %w[md5 raw_md5 poster],
      "tags" => %w[id name post_count category],
      "tag_quarantines" => %w[tag_id state],
      "mod_actions" => %w[category subject_type subject_id description creator_id created_at],
      "users" => %w[id name],
      "user_name_change_requests" => %w[id user_id original_name created_at],
      "post_flags" => %w[reason],
      "artist_claims" => %w[status tag_name creator_gallery_id],
      "creator_galleries" => %w[id matrix_id slug],
      "character_claims" => %w[tag_name creator_gallery_id creator_slug],
      "creator_groups" => %w[creator_gallery_id name],
      "fourier_post_creators" => %w[post_id mxid],
      "tag_aliases" => %w[status consequent_name],
      "wiki_pages" => %w[title],
      "artists" => %w[name],
    }.freeze

    METRICS = %w[
      kept:media_assets kept:media_metadata kept:upload_media_assets kept:ai_tags kept:uploads kept:matrix_media
      kept:matrix_rooms kept:post_room_links kept:fourier_generation_metadata kept:fourier_tag_sources
      tags:post_count_sum tags:by_category tags:creator_tag_sizes posts:tag_counts
      jail:deletions jail:legal_holds jail:post_jail_rows jail:deleted_with_tag flags:categories
      claims:artist_standing claims:character_qualifier groups:named_for_creator creators:recorded_with_gallery
      creators:gallery_has_master_tag creators:account_named_as_master_tag creators:generation_owned_by_creator
      mxc:post_source_matches joins:alias_consequent_exists joins:wiki_title_is_tag joins:artist_name_is_tag
    ].freeze

    # The SQL function's row-count tables and metric names, refusing on drift.
    def self.sql_contract
      sql = File.read(VERIFY_PATH)
      body = sql[/CREATE FUNCTION pg_temp\.anon_shape\(\).*?\n\$fn\$;/m] or
        AnonStream.refuse("no pg_temp.anon_shape() in #{VERIFY_PATH}", "restore the shape function")
      list = body[/FOREACH tname IN ARRAY ARRAY\[(.*?)\] LOOP/m, 1] or
        AnonStream.refuse("anon_shape() has no row-count table list", "restore its FOREACH ARRAY list")
      tables = list.scan(/'([a-z0-9_]+)'/).flatten
      names = body.scan(/metric := '([^']+)'(?! \|\|)/).flatten
      missing = names - METRICS
      extra = METRICS - names
      if missing.any? || extra.any?
        AnonStream.refuse("anon_shape() and #{__FILE__} disagree on metrics (SQL only: #{missing.join(", ")}; Ruby only: #{extra.join(", ")})",
                          "give every SQL metric its rule in #{File.basename(__FILE__)}, the same counts by the same definition")
      end
      tables
    end

    def initialize(row_tables:, server:, jail:, jail_tag:, pseudonymized:, matrix_prefixes:)
      @row_tables = row_tables
      @rows = Hash.new(0)
      @srv = server
      @jail = jail
      @jtag = jail_tag
      @pse = pseudonymized.sort_by { [-it.length, it] }
      @mst = matrix_prefixes
      @d = Hash.new { |h, k| h[k] = [] }
      @fts_public = 0
      # Production holds millions of rows in the tables below, so they are kept
      # as tallies, sums and packed buffers rather than a Ruby object per row.
      @posts = {}                       # md5 (binary) => post id
      @post_source = {}                 # post id => source.hash, mxc-shaped sources only
      @room_ids = {}                    # room ids named by posts
      @tag_counts = [0, 0, 0]
      @posts_seen = false
      @deleted_with_tag = 0
      @asset_ids = []                   # media_assets ids, and their md5s packed 16 bytes each
      @asset_md5 = +"".b
      @per_asset = Hash.new { |h, k| h[k] = Hash.new(0) } # table => asset id => rows
      @link_rooms = Hash.new(0)         # post_room_links: room id => rows
      @uma_upload = []                  # upload_media_assets: upload ids and asset ids, parallel
      @uma_asset = []
      @flags = [0, 0, 0]
    end

    def need?(table) = COLUMNS.key?(table)

    def count(table) = (@rows[table] += 1)

    def fts(is_public) = (@fts_public += 1 if is_public)

    # f is a COPY row split on tabs, idx its column positions.
    def feed(table, idx, f)
      v = ->(c) { AnonStream.dec(f[idx.fetch(c)]) }
      case table
      when "posts"
        id = v["id"].to_i
        @posts[[v["md5"]].pack("H*")] = id
        src = v["source"]
        @post_source[id] = src.hash if src&.start_with?("mxc://")
        AnonStream.arr_parse(v["room_ids"])&.each { @room_ids[it.to_i] = true unless it.nil? }
        @posts_seen = true
        @tag_counts[0] += v["tag_count"].to_i
        @tag_counts[1] += v["tag_count_artist"].to_i
        @tag_counts[2] += v["tag_count_character"].to_i
        @deleted_with_tag += 1 if v["is_deleted"] == "t" && v["tag_string"].to_s.split(" ", -1).include?(@jtag)
      when "media_assets"
        @asset_ids << v["id"].to_i
        @asset_md5 << [v["md5"].to_s].pack("H32")
      when "media_metadata", "ai_tags"
        (a = v["media_asset_id"]) && (@per_asset[table][a.to_i] += 1)
      when "post_room_links"
        (r = v["matrix_room_id"]) && (@link_rooms[r.to_i] += 1)
      when "upload_media_assets"
        @uma_upload << v["upload_id"]&.to_i
        @uma_asset << v["media_asset_id"]&.to_i
      when "post_flags"
        r = v["reason"].to_s
        @flags[0] += 1 if r == "Unapproved in three days"
        @flags[1] += 1 if r.start_with?("Unapproved in three days after returning to moderation queue")
        @flags[2] += 1 if r.start_with?("troll jail")
      else
        @d[table] << COLUMNS.fetch(table).map { v[it] }
      end
    end

    def metrics
      row_counts.merge(kept).merge(tag_metrics).merge(jail_metrics).merge(cross_metrics)
    end

    private

    def row_counts = @row_tables.to_h { ["rows:#{it}", @rows[it].to_s] }

    def md5?(m) = !m.nil? && @posts.key?([m].pack("H*"))

    def kept
      pinned = @d["post_replacements"].flatten.compact.to_h { [it.to_i, true] }
      assets = {}
      @asset_ids.each_with_index { |id, i| assets[id] = true if @posts.key?(@asset_md5.byteslice(i * 16, 16)) || pinned.key?(id) }
      has_uma = {}
      good_uma = {}
      @uma_upload.each_with_index do |u, i|
        a = @uma_asset[i]
        has_uma[u] = true
        good_uma[u] = true if a.nil? || assets.key?(a)
      end
      mxcs = @d["post_mxcs"].filter_map { |m, _, _| m }.to_h { [it, true] }
      kept_media = @d["matrix_media"].select { |m, _| mxcs.key?(m) }
      rooms = @room_ids.merge(kept_media.flat_map { |_, r| AnonStream.arr_parse(r).to_a.compact.map(&:to_i) }.to_h { [it, true] })
      {
        "kept:media_assets" => assets.size,
        "kept:media_metadata" => @per_asset["media_metadata"].sum { |a, n| assets.key?(a) ? n : 0 },
        "kept:upload_media_assets" => @uma_asset.count { it.nil? || assets.key?(it) },
        "kept:ai_tags" => @per_asset["ai_tags"].sum { |a, n| assets.key?(a) ? n : 0 },
        "kept:uploads" => @d["uploads"].count { |(id)| !has_uma.key?(id.to_i) || good_uma.key?(id.to_i) },
        "kept:matrix_media" => kept_media.size,
        "kept:matrix_rooms" => @d["matrix_rooms"].count { |(id)| rooms.key?(id.to_i) },
        "kept:post_room_links" => @link_rooms.sum { |r, n| rooms.key?(r) ? n : 0 },
        "kept:fourier_generation_metadata" => @d["fourier_generation_metadata"].count { |m, raw, _| md5?(m) || md5?(raw) },
        "kept:fourier_tag_sources" => @fts_public,
      }.transform_values(&:to_s)
    end

    def banished_ids = @banished_ids ||= @d["tag_quarantines"].select { |_, s| s == "banished" }.to_h { |t, _| [t.to_i, true] }

    def banished_names = @banished_names ||= @d["tags"].select { |id, *| banished_ids.key?(id.to_i) }.to_h { |_, n, *| [n, true] }

    def live_tag_names = @live_tag_names ||= @d["tags"].reject { |id, *| banished_ids.key?(id.to_i) }.to_h { |_, n, *| [n, true] }

    def tag_names = @tag_names ||= @d["tags"].to_h { |_, n, *| [n, true] }

    def pse?(name) = @pse.any? { name.start_with?(it) }

    def strip_pse(name) = (p = @pse.find { name.start_with?(it) }) ? name.delete_prefix(p) : name

    def localpart(mxid) = mxid&.match(/\A@([^:]+):/)&.[](1)

    def server_of(mxid) = mxid&.match(/\A@[^:]+:(.+)\z/m)&.[](1)

    def tag_metrics
      tags = @d["tags"]
      by_cat = tags.group_by { |_, _, _, c| c.to_i }.sort.map { |c, ts| "#{c}=#{ts.size}" }
      sizes = tags.select { |id, n, *| pse?(n.downcase) && !banished_ids.key?(id.to_i) }.map { |_, _, pc, _| pc.to_i }.sort
      {
        "tags:post_count_sum" => tags.empty? ? nil : tags.sum { |_, _, pc, _| pc.to_i }.to_s,
        "tags:by_category" => by_cat.empty? ? nil : by_cat.join(","),
        "tags:creator_tag_sizes" => Digest::MD5.hexdigest(sizes.join(",")),
        "posts:tag_counts" => @posts_seen ? @tag_counts.join("/") : nil,
      }
    end

    # The name a jail template's author had when the row was written: the
    # original name of their first rename after it, else their current name.
    def jailed_by?(creator_id, created_at)
      user = users[creator_id]
      first = renames[creator_id]&.select { |c, _, _| c > created_at }&.min_by { |c, id, _| [c, id] }
      name = first&.[](2) || user
      [name, user].any? { !it.nil? && @jail.include?(it.downcase) }
    end

    def users = @users ||= @d["users"].to_h { |id, n| [id.to_i, n] }

    def renames = @renames ||= @d["user_name_change_requests"].group_by { |_, u, _, _| u.to_i }.transform_values { |rs| rs.map { |id, _, o, c| [c, id.to_i, o] } }

    def jail_metrics
      deletions = @d["mod_actions"].select do |cat, st, sid, desc, *|
        cat == "42" && st == "Post" && !sid.nil? && desc.to_s.start_with?("deleted post ##{sid}, reason: troll jail: ")
      end
      {
        "jail:deletions" => deletions.count { |*, cr, at| jailed_by?(cr.to_i, at) },
        "jail:legal_holds" => deletions.count { |_, _, sid, desc, cr, at| desc.start_with?("deleted post ##{sid}, reason: troll jail: radioactive") && jailed_by?(cr.to_i, at) },
        "jail:post_jail_rows" => @d["mod_actions"].count { |cat, _, _, desc, *| cat == "1114" && desc.to_s.start_with?("jailed post #") && desc.index(", reason: troll jail", 13) },
        "jail:deleted_with_tag" => @deleted_with_tag,
        "flags:categories" => @flags.join("/"),
      }.transform_values(&:to_s)
    end

    def galleries = @galleries ||= @d["creator_galleries"].to_h { |id, m, s| [id.to_i, [m, s]] }

    def master_tag?(local) = !local.nil? && @mst.any? { live_tag_names.key?(it + local.downcase) }

    def cross_metrics
      gallery_mx = galleries.values.filter_map { |m, _| m&.downcase }.to_h { [it, true] }
      by_post = @d["fourier_post_creators"].group_by { |p, _| p.to_i }
      {
        "claims:artist_standing" => @d["artist_claims"].count do |st, tag, gid|
          g = galleries[gid.to_i]
          t = tag.to_s.downcase
          g && st == "approved" && pse?(t) && !banished_names.key?(tag) &&
            (@mst.any? { t.start_with?(it) } || (!(l = localpart(g[0])).nil? && strip_pse(t) == l.downcase))
        end,
        "claims:character_qualifier" => @d["character_claims"].count do |tag, gid, slug|
          q = tag.to_s.match(/_\(([^()]+)\)\z/)&.[](1)
          owner = (gid && galleries[gid.to_i])&.[](1) || slug
          !q.nil? && !owner.nil? && q.downcase == owner.downcase && !banished_names.key?(tag)
        end,
        "groups:named_for_creator" => @d["creator_groups"].count do |gid, name|
          m = galleries[gid.to_i]&.first
          l = localpart(m)
          server_of(m)&.downcase == @srv && !l.nil? && @mst.any? { name.to_s.start_with?("#{it}#{l.downcase}_") }
        end,
        "creators:recorded_with_gallery" => @d["fourier_post_creators"].count { |_, m| !m.nil? && gallery_mx.key?(m.downcase) },
        "creators:gallery_has_master_tag" => galleries.values.count { |m, _| server_of(m)&.downcase == @srv && master_tag?(localpart(m)) },
        "creators:account_named_as_master_tag" => users.values.count { master_tag?(it) },
        "creators:generation_owned_by_creator" => @d["fourier_generation_metadata"].sum do |m, _, poster|
          pid = m && @posts[[m].pack("H*")]
          next 0 if pid.nil? || poster.nil?

          by_post.fetch(pid, []).count { |_, mx| mx&.downcase == poster.downcase }
        end,
        # Only mxc-shaped post sources are kept: post_mxcs holds mxc URIs, so no
        # other source can equal one. Were that ever false, this count would
        # fall below SQL's and verify phase=stream would name the metric.
        "mxc:post_source_matches" => @d["post_mxcs"].count { |m, pid, src| src == "post_source" && !m.nil? && @post_source[pid.to_i] == m.hash },
        "joins:alias_consequent_exists" => @d["tag_aliases"].count { |st, c| st == "active" && tag_names.key?(c) },
        "joins:wiki_title_is_tag" => @d["wiki_pages"].count { |(t)| tag_names.key?(t) },
        "joins:artist_name_is_tag" => @d["artists"].count { |(n)| tag_names.key?(n) },
      }.transform_values(&:to_s)
    end
  end
end
# rubocop:enable Rails
