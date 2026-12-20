# frozen_string_literal: true

require "test_helper"

class PostNeighborsTest < ActiveSupport::TestCase
  include TagQuarantineTestHelper

  # The engine's prev/next must match adjacency in the list Danbooru itself
  # builds for that order (order_matches). Validates the keyset seek against the
  # real ordering for every covered sort. (Class-level so `should` blocks see it.)
  def assert_matches_ordering(order)
    search = "status:any order:#{order}"
    ordered = Post.user_tag_match(search, @user).to_a
    ordered.each_with_index do |post, idx|
      nav = PostNeighbors.new(post: post, tags: search, user: @user)
      expected_prev = idx.positive? ? ordered[idx - 1].id : nil
      expected_next = (idx < ordered.size - 1) ? ordered[idx + 1].id : nil
      assert_equal expected_prev, nav.prev_id, "prev of ##{post.id} in order:#{order}" if expected_prev
      assert_nil nav.prev_id, "prev of first ##{post.id} in order:#{order}" if expected_prev.nil?
      assert_equal expected_next, nav.next_id, "next of ##{post.id} in order:#{order}" if expected_next
      assert_nil nav.next_id, "next of last ##{post.id} in order:#{order}" if expected_next.nil?
    end
  end

  # The flank candidates (run): the DEPTH posts either side of each post are
  # the next and previous DEPTH rows of the same built ordering, nearest
  # first, and `more` says whether a row lies past them.
  def assert_run_matches_ordering(order, depth)
    search = "status:any order:#{order}"
    ordered = Post.user_tag_match(search, @user).to_a
    ordered.each_with_index do |post, idx|
      nav = PostNeighbors.new(post: post, tags: search, user: @user)
      after = ordered[(idx + 1)..]
      before = ordered[0...idx].reverse
      nxt = nav.run(:next, depth)
      prv = nav.run(:prev, depth)
      assert_equal after.first(depth).map(&:id), nxt[:ids], "next #{depth} of ##{post.id} in order:#{order}"
      assert_equal before.first(depth).map(&:id), prv[:ids], "prev #{depth} of ##{post.id} in order:#{order}"
      assert_equal after.size > depth, nxt[:more], "next more of ##{post.id} in order:#{order}"
      assert_equal before.size > depth, prv[:more], "prev more of ##{post.id} in order:#{order}"
    end
  end

  context "PostNeighbors" do
    setup do
      @user = create(:user)
      CurrentUser.user = @user
      # Distinct id, created_at, score, fav_count, tag_count so no sort has ties
      # (equal keys would make the DB tiebreak ambiguous against the keyset's).
      @posts = (0...6).map do |i|
        travel_to((30 - i * 2).days.ago) do
          # Distinct tag NAMES so tag_count (distinct-tag count) is distinct per post.
          create(:post, score: i * 7, fav_count: i * 3, tag_string: (0..i).map { |j| "tag#{j}" }.join(" "))
        end
      end
    end

    teardown do
      CurrentUser.user = nil
    end

    should "match the built ordering across id/posted/date/score/favcount/change/tagcount sorts" do
      %w[id id_desc posted posted_desc posted_asc created_at created_at_asc score score_asc favcount favcount_asc change change_asc tagcount tagcount_asc].each do |order|
        assert_matches_ordering(order)
      end
    end

    should "default to posted_desc when the query has no order, as the HTML listing does" do
      nav = PostNeighbors.new(post: @posts[3], tags: "status:any", user: @user)
      assert_equal "posted_desc", nav.order
      # posted_desc renders newest-first, so prev (<-) is the newer post and
      # next (->) the older one. Here the original dates follow the ids.
      assert_equal @posts[4].id, nav.prev_id
      assert_equal @posts[2].id, nav.next_id
    end

    # Archive ingest uploads old posts today: the original date runs against
    # the id. The posted keyset must walk the dates, not the ids.
    should "walk the original date, not the id, under the posted orders" do
      dates = [3, 0, 5, 1, 4, 2].map { |d| Time.utc(2019, 1, 1) + d.days }
      @posts.each_with_index { |post, i| post.update_columns(source_created_at: dates[i], source_created_at_precision: "estimated") } # rubocop:disable Rails/SkipsModelValidations -- fixture keys only
      %w[posted posted_desc posted_asc].each { |order| assert_matches_ordering(order) }

      by_date = @posts.zip(dates).sort_by { |_, date| -date.to_i }.map(&:first)
      nav = PostNeighbors.new(post: by_date[2], tags: "status:any", user: @user)
      assert_equal by_date[1].id, nav.prev_id
      assert_equal by_date[3].id, nav.next_id
      # An equal date falls back to the id, as the listing's tiebreak does.
      @posts[1].update_columns(source_created_at: dates[0]) # rubocop:disable Rails/SkipsModelValidations -- fixture keys only
      %w[posted posted_asc].each { |order| assert_matches_ordering(order) }
    end

    should "return nil at the ends of the sequence" do
      ordered = Post.user_tag_match("status:any order:id_desc", @user).to_a
      assert_nil PostNeighbors.new(post: ordered.first, tags: "order:id_desc", user: @user).prev_id
      assert_nil PostNeighbors.new(post: ordered.last, tags: "order:id_desc", user: @user).next_id
    end

    should "draw neighbours only from the filtered set (same-artist gallery style)" do
      # Only even-indexed posts carry the "b" tag; neighbours must skip the rest.
      @posts.each_with_index { |p, i| p.update!(tag_string: "#{p.tag_string} b") if i.even? }
      subset = [@posts[0], @posts[2], @posts[4]]
      nav = PostNeighbors.new(post: @posts[2], tags: "b order:id_asc", user: @user)
      assert_equal subset[0].id, nav.prev_id
      assert_equal subset[2].id, nav.next_id
    end

    context "run, the flank candidates" do
      setup do
        # Ten posts: more than DEPTH either side of the middle ones, so `more`
        # is exercised both ways. Distinct file sizes and pixel counts, as the
        # other sorts' keys are distinct: order:filesize has no id tiebreak.
        @posts += (6...10).map do |i|
          travel_to((30 - (i * 2)).days.ago) do
            create(:post, score: i * 7, fav_count: i * 3, tag_string: (0..i).map { |j| "tag#{j}" }.join(" "))
          end
        end
        @posts.each_with_index do |post, i|
          post.media_asset.update_columns(file_size: 1000 + ((i * 37 % 10) * 100), image_width: 100 + (i * 3 % 10), image_height: 100) # rubocop:disable Rails/SkipsModelValidations -- fixture keys only
        end
      end

      should "give the next and previous DEPTH rows of the built ordering for every keyset sort" do
        assert_equal 6, PostNeighbors::DEPTH
        %w[id id_desc posted posted_desc posted_asc created_at created_at_asc score score_asc favcount favcount_asc change change_asc tagcount tagcount_asc filesize filesize_asc mpixels mpixels_asc].each do |order|
          assert_run_matches_ordering(order, PostNeighbors::DEPTH)
        end
      end

      should "honour the depth on the id-walk fallback (random, and a post with no sort key)" do
        assert_run_matches_ordering("id_desc", 3)
        nav = PostNeighbors.new(post: @posts[5], tags: "status:any order:random", user: @user)
        assert_equal @posts[6..8].map(&:id), nav.run(:prev, 3)[:ids]
        assert_equal @posts[2..4].reverse.map(&:id), nav.run(:next, 3)[:ids]

        # A post with no media asset has no filesize key: the id walk again.
        @posts[5].stubs(:media_asset).returns(nil)
        nav = PostNeighbors.new(post: @posts[5], tags: "status:any order:filesize", user: @user)
        assert_equal @posts[2..4].reverse.map(&:id), nav.run(:next, 3)[:ids]
        assert nav.run(:next, 3)[:more]
      end

      # `exactly K remain` is not `more`.
      should "say more exactly" do
        ordered = Post.user_tag_match("status:any order:id_desc", @user).to_a
        at = ->(i) { PostNeighbors.new(post: ordered[i], tags: "order:id_desc", user: @user) }
        six_after = ordered.size - 7
        assert_equal({ ids: ordered[(six_after + 1)..].map(&:id), more: false }, at.call(six_after).run(:next, 6))
        assert_equal({ ids: ordered[(six_after)..(six_after + 5)].map(&:id), more: true }, at.call(six_after - 1).run(:next, 6))
        assert_equal({ ids: [], more: false }, at.call(ordered.size - 1).run(:next, 6))
        assert_equal({ ids: [], more: false }, at.call(0).run(:prev, 6))
      end

      should "agree with next_id and prev_id at depth 1" do
        ordered = Post.user_tag_match("status:any order:score", @user).to_a
        ordered.each do |post|
          nav = PostNeighbors.new(post: post, tags: "status:any order:score", user: @user)
          assert_equal [nav.next_id].compact, nav.run(:next, 1)[:ids]
          assert_equal [nav.prev_id].compact, nav.run(:prev, 1)[:ids]
        end
      end

      # One keyset seek per side however deep: a per-candidate lookup creeping
      # in would multiply every post view's neighbour cost by DEPTH. (Building
      # the search itself may ask a fixed question or two first; that count
      # must not move with the depth either.)
      should "issue one keyset query per side, fetching DEPTH + 1 rows" do
        capture = lambda do |dir, depth|
          seen = []
          nav = PostNeighbors.new(post: @posts[5], tags: "status:any order:filesize", user: @user)
          sub = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
            seen << [payload[:sql], Array(payload[:type_casted_binds]).map { it.respond_to?(:value) ? it.value : it }] unless payload[:name] == "SCHEMA"
          end
          nav.run(dir, depth)
          ActiveSupport::Notifications.unsubscribe(sub)
          seen
        end

        capture.call(:next, 1) # warm the per-process caches the search reads
        %i[next prev].each do |dir|
          deep = capture.call(dir, PostNeighbors::DEPTH)
          assert_equal capture.call(dir, 1).size, deep.size, "statements at depth 1 vs #{PostNeighbors::DEPTH}"
          seeks = deep.select { |sql, _| sql.include?('FROM "posts"') && sql.include?("ORDER BY") }
          assert_equal 1, seeks.size, seeks.map(&:first).join("\n")
          sql, binds = seeks.first
          limit = sql[/LIMIT (\d+)/, 1] || binds.last
          assert_equal PostNeighbors::DEPTH + 1, limit.to_i, sql
        end
      end
    end

    should "fall back to the id walk for an unsupported order (random)" do
      nav = PostNeighbors.new(post: @posts[3], tags: "status:any order:random", user: @user)
      # random isn't keyset-able; fall back to id walk (prev = newer, next = older).
      assert_equal @posts[4].id, nav.prev_id
      assert_equal @posts[2].id, nav.next_id
    end
  end

  # The ids a search finds for `viewer`, with this request's memo cleared.
  def ids(search, viewer)
    CreatorVisibility.forget!
    Post.user_tag_match(search, viewer).pluck(:id)
  end

  # The creator-prefix id list a search carried until 2026-10-24: the pluck
  # of every post under a hidden prefix, or the one literal it was sent as
  # past Searchable::LONG_IN_LIST. Not a plain NOT IN: random's rolls send
  # the posts already drawn as one.
  HIDDEN_IDS = /\ASELECT "posts"\."id" FROM "posts" WHERE string_to_array\(posts\.tag_string, ' '\) && ARRAY\[|unnest\('\{/

  # Every statement `block` sends, but the schema reads.
  def statements
    sqls = []
    sub = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| sqls << payload[:sql] unless payload[:name] == "SCHEMA" }
    yield
    sqls
  ensure
    ActiveSupport::Notifications.unsubscribe(sub)
  end

  # THE HIDDEN-TAG ROW FILTER (PostQuery#hidden_tags_condition). The
  # neighbours' keyset reads and random's rolls carried the viewer's
  # creator-prefix exclusion as an id list -- for a Member on production
  # 60,758 ids, plucked by a 290-380 ms statement on every payload, compiled
  # into each of 5-8 searches at 85-133 ms of Ruby apiece, and sent as a 460
  # KB literal in every statement (1.38 MB in a roll) -- plus each gated and
  # banished tag as its own negated term, which split tag_string once per
  # term per row. The same exclusion is one row filter over the names, on
  # every implicit search since 2026-10-24. It must not change the answer:
  # "a surface must not change the answer" (PostQuery#deleted_metatags), so
  # each search is held to what the posts themselves say (Post#hidden_from?)
  # over every post its query matches (Post.bulk_tag_match).
  context "the hidden-tag row filter" do
    setup do
      @dir = Dir.mktmpdir("rowfilter-prefixes")
      @path = File.join(@dir, "creator_prefixes.yml")
      File.write(@path, <<~YAML)
        editors: []
        prefixes:
          - {prefix: rfadm_, provenance: Test, target_kind: site, target: example.org, scope: all, visible_to: admins}
          - {prefix: rfmem_, provenance: Test, target_kind: site, target: example.org, scope: all, visible_to: members}
      YAML
      @was = ENV.fetch("FOURIER_CREATOR_PREFIXES", nil)
      ENV["FOURIER_CREATOR_PREFIXES"] = @path
      Danbooru.config.stubs(:banished_posts_withheld?).returns(true)
      CreatorPrefixes.reset!

      @admin = create(:admin_user)
      @member = create(:user)
      @reader = create(:user, sees_restricted_posts: true)
      @allowed = create(:user)
      gated = Danbooru.config.restricted_tags.first
      @plain = as(@admin) { create(:post, tag_string: "rfq plain_a") }
      @hidden = as(@admin) { create(:post, tag_string: "rfq rfadm_alice") }
      @released = as(@admin) { create(:post, tag_string: "rfq rfadm_bob") }
      @members_only = as(@admin) { create(:post, tag_string: "rfq rfmem_carol") }
      @gated = as(@admin) { create(:post, tag_string: "rfq #{gated}") }
      @banished = as(@admin) { create(:post, tag_string: "rfq rf_banished_tag") }
      @plain_b = as(@admin) { create(:post, tag_string: "rfq plain_b") }
      @own_gated = as(@allowed) { create(:post, uploader: @allowed, tag_string: "rfq #{gated}") }
      banish_tags!("rf_banished_tag")
      CreatorTagRelease.set!("rfadm_bob", released: true, by: @admin)
      CreatorVisibility.forget!
      @viewers = { anonymous: User.anonymous, member: @member, reader: @reader, admin: @admin, allowed: @allowed }
    end

    teardown do
      ENV["FOURIER_CREATOR_PREFIXES"] = @was
      CreatorPrefixes.reset!
      FileUtils.rm_rf(@dir)
    end

    # The filter's SHAPE is its cost. NOT (tags && ARRAY[names]) compares every
    # tag of a row with every name: with 235 names on a 2.1M-row synthetic
    # posts table (dev postgres, 2026-10-18) it cost 87 us a row -- 17.4 s over
    # 200,000 rows -- where a hashed = ANY over the row's own tags cost 6 us,
    # and the planner priced && as nearly free, so it would choose a plan that
    # evaluates it on every matching row. Measured against the old id list too
    # (0.19 us a row once its literal is parsed); see hidden_tags_condition.
    should "probe each of a row's tags against the names by hash, not compare every pair" do
      condition = PostQuery.new("rfq", current_user: @member).with_implicit_metatags.hidden_tags_condition
      assert_match(/\ANOT EXISTS \(SELECT 1 FROM unnest\(string_to_array\(posts\.tag_string, ' '\)\) AS hidden\(name\) WHERE hidden\.name = ANY\('\{[^']*'::text\[\]\)\)\z/, condition)
      assert_no_match(/&&/, condition)
    end

    should "hide what the fixtures say, so the comparison below compares something" do
      member = ids("rfq order:id_desc", @member)
      assert_not_includes member, @hidden.id, "an admins-only prefix is hidden from a member"
      assert_includes member, @released.id, "a released creator is not"
      assert_includes member, @members_only.id
      assert_not_includes member, @gated.id
      assert_not_includes member, @banished.id
      assert_not_includes ids("rfq order:id_desc", User.anonymous), @members_only.id
      assert_includes ids("rfq order:id_desc", @reader), @gated.id
      allowed = ids("rfq order:id_desc", @allowed)
      assert_includes allowed, @own_gated.id, "a viewer's own gated upload stays theirs"
      assert_not_includes allowed, @gated.id
    end

    should "find the posts each viewer may see, in the search's order, for every viewer and search" do
      ["rfq order:id_desc", "rfq order:id_asc", "rfq plain_a", "rfadm_alice", "rfq -plain_a", "order:score"].each do |search|
        @viewers.each do |who, viewer|
          seen = Post.bulk_tag_match(search, viewer).reject { |post| post.is_deleted? || post.hidden_from?(viewer) }.map(&:id)
          assert_equal seen, ids(search, viewer), "#{who}: #{search}"
        end
      end
    end

    # The viewers who may walk: below full browsing the walk is refused
    # (browsing_tier_test.rb), whatever the filter.
    should "give the neighbours the runs of the search's ordering, with no hidden-id list" do
      walkers = @viewers.select { |_who, viewer| viewer.can_browse_freely? }
      assert_equal(@viewers.size - 1, walkers.size, "fixture: only the anonymous viewer is below full browsing")
      orderings = walkers.transform_values { |viewer| ids("rfq order:id_desc", viewer) }
      sqls = statements do
        walkers.each do |who, viewer|
          ordered = orderings[who]
          ordered.each_with_index do |id, i|
            CreatorVisibility.forget!
            nav = PostNeighbors.new(post: Post.find(id), tags: "rfq order:id_desc", user: viewer)
            assert_equal ordered[(i + 1)..].first(PostNeighbors::DEPTH), nav.run(:next)[:ids], "#{who}: next of ##{id}"
            assert_equal ordered[0...i].reverse.first(PostNeighbors::DEPTH), nav.run(:prev)[:ids], "#{who}: prev of ##{id}"
          end
        end
      end
      assert_empty sqls.grep(HIDDEN_IDS)
    end

    should "build a payload without the hidden-id pluck or any statement over 20 KB" do
      CreatorVisibility.forget!
      payload = nil
      sqls = statements { payload = as(@member) { PostSurface.new(post: @plain, viewer: @member, query: "rfq").payload } }

      listed = payload[:presets].flat_map { (it[:prev_candidates] + it[:next_candidates]).pluck(:id) }
      assert_includes listed, @plain_b.id, "fixture: the flanks were built"
      [@hidden, @gated, @banished].each { assert_not_includes listed, it.id }
      assert_empty sqls.grep(HIDDEN_IDS)
      assert_operator sqls.map(&:bytesize).max, :<, 20_000
    end
  end
end
