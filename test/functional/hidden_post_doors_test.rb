# frozen_string_literal: true

require "test_helper"

# A hidden post answers nothing, by ANY door (Post#hidden_from?): not the page,
# not the tags, not the id. /posts/:id, its json, modulation.json and the tag
# sources honoured that; every OTHER record that names a post did not. Measured
# anonymously against production on 2026-10-01, for jailed post 413157 whose
# own page 404s:
#
#   /post_versions.json?search[post_id]=  its whole tag history, source, updater
#   /artist_commentaries.json             "Posted by X in /trash/ thread N"
#   /post_flags.json, /mod_actions.json   "troll jail: shock" with the post id
#   /post_events.json, /favorites.json    the id, who faved it
#   /counts/posts.json?tags=id:N          1 -- an existence oracle
#   /related_tag.json?query=troll_jail    the tags jailed posts carry
#   /iqdb_queries.json?post_id=N          the post, its tags, source, uploader
#
# One rule closes all of them (Post.hidden_from, applied by
# ApplicationRecord.paginated_search and ApplicationController#authorize), so
# this file asks each door the same three questions: a signed-out visitor and
# a member see nothing of a jailed or deleted post, an admin sees an ordinary
# deletion as before, and no admin sees a jailed one (no reveal, 2026-10-12).
#
# Deleted-post visibility and the banished-post rule are both relaxed under
# test (the fork restriction pattern), so they are stubbed to the production
# shape here.
class HiddenPostDoorsTest < ActionDispatch::IntegrationTest
  include TagQuarantineTestHelper

  JAIL = "troll_jail"
  BOARD = "https://boards.4chan.org/trash/thread/12345#p12346"
  ATTRIBUTION = "Posted by Anonymous in /trash/ thread 12345, post 12346"
  SECRET = "secret_prompt_tag"
  CREATOR = "@alice:41chan.net"

  def json_ids(path, user = nil, **params)
    user ? get_auth(path, user, params: params, as: :json) : get(path, params: params, as: :json)
    assert_response :success, "#{path} #{params.inspect} as #{user&.name || "anonymous"}"
    response.parsed_body.pluck("id")
  end

  def json_rows(path, user = nil, **params)
    user ? get_auth(path, user, params: params, as: :json) : get(path, params: params, as: :json)
    assert_response :success, "#{path} #{params.inspect} as #{user&.name || "anonymous"}"
    response.parsed_body
  end

  def status_of(path, user = nil, **params)
    user ? get_auth(path, user, params: params, as: :json) : get(path, params: params, as: :json)
    response.status
  end

  def count_for(tags, user = nil)
    user ? get_auth(posts_counts_path(format: :json), user, params: { tags: tags }) : get(posts_counts_path(format: :json), params: { tags: tags })
    assert_response :success
    response.parsed_body.dig("counts", "posts")
  end

  def viewers
    { "anonymous" => nil, "member" => @member }
  end

  # The F-B10 post's own version rows: post versions live behind their own
  # connection, so the test database can hold other runs' rows for the same
  # post id.
  def own(rows)
    rows.select { |row| row["post_id"] == @post.id && row["id"] > @first_version }
  end

  context "With deleted and jailed posts hidden as in production" do
    setup do
      Danbooru.config.stubs(:deleted_post_visibility_level).returns(User::Levels::ADMIN)
      Danbooru.config.stubs(:banished_posts_withheld?).returns(true)
      banish_tags!("gore")

      @bot = create(:builder_user)
      @member = create(:user)
      @fan = create(:gold_user)
      @admin = create(:admin_user)

      as(@bot) do
        @jailed = as_the_jail { create(:post, tag_string: "landscape hidden_marker #{JAIL}", source: BOARD, uploader: @bot) }
        @deleted = create(:post, tag_string: "landscape deleted_marker", source: BOARD, uploader: @bot)
        @visible = create(:post, tag_string: "landscape", source: BOARD, uploader: @bot)
      end

      [@jailed, @deleted, @visible].each do |post|
        as(@bot) { create(:artist_commentary, post: post, original_title: "", original_description: ATTRIBUTION, translated_title: "", translated_description: "") }
        # A favorite casts an upvote too (Favorite#upvote_post_on_create).
        create(:favorite, post: post, user: @fan)
      end

      @jailed.delete!("troll jail: shock", user: @admin)
      @deleted.delete!("ordinary deletion", user: @admin)
      @jailed.reload
      @deleted.reload

      assert @jailed.is_deleted? && @jailed.has_tag?(JAIL)
      assert @jailed.versions.any?, "fixture: the jailed post has versions"
    end

    # fourier-sampling-c2's check a (2026-10-08): PostPreviewComponent#render?
    # asks hidden_beyond_deletion? now, which does not carry banishment --
    # that lives on the deletion side -- so render? must still withhold a
    # jailed post itself, even from a strip that shows deleted posts, and a
    # RELEASED one (live, banished tag kept) from an admin.
    should "not draw a jailed or released banished post in a preview strip" do
      # Created carrying a banished tag, so the booru jails it; then released
      # as a release leaves it: live, the banished tag kept.
      released = as(@admin) { create(:post, tag_string: "landscape #{TagBanishment.list.first}", source: BOARD, uploader: @admin) }
      released.update!(is_deleted: false)
      assert released.reload.tag_array.intersect?(TagBanishment.post_tags)
      [@admin, @member, User.anonymous].each do |user|
        assert_not PostPreviewComponent.new(post: @jailed, current_user: user, show_deleted: true).render?, user.name
        assert_not PostPreviewComponent.new(post: released, current_user: user).render?, user.name
      end
      assert PostPreviewComponent.new(post: @deleted, current_user: @admin, show_deleted: true).render?, "an ordinary deletion still draws for an admin"
      assert PostPreviewComponent.new(post: released, current_user: User.system).render?, "the pipeline still sees it"
    end

    context "post versions" do
      should "show a signed-out visitor and a member nothing of a hidden post" do
        viewers.each do |who, user|
          [@jailed, @deleted].each do |post|
            assert_empty json_ids(post_versions_path, user, search: { post_id: post.id }), "#{who}, post ##{post.id}"
          end
          rows = json_rows(post_versions_path, user, limit: 1000)
          assert_not_includes rows.pluck("post_id"), @jailed.id, who
          assert_includes rows.pluck("post_id"), @visible.id, who
        end
      end

      # Matched by post id, not by emptiness: post versions live behind their
      # own connection, so the test database can hold other runs' rows.
      should "not match a hidden post's tags in a tag search" do
        viewers.each do |who, user|
          assert_not_includes json_rows(post_versions_path, user, search: { changed_tags: JAIL }).pluck("post_id"), @jailed.id, who
          assert_not_includes json_rows(post_versions_path, user, search: { tag_matches: "hidden_marker" }).pluck("post_id"), @jailed.id, who
        end
        assert_not_includes json_rows(post_versions_path, @admin, search: { changed_tags: JAIL }).pluck("post_id"), @jailed.id
      end

      should "hide a jailed post's versions from an admin, as its page is, and show an ordinary deletion's" do
        assert_empty json_ids(post_versions_path, @admin, search: { post_id: @jailed.id })
        assert_not_empty json_ids(post_versions_path, @admin, search: { post_id: @deleted.id })
      end
    end

    context "artist commentary" do
      should "show a signed-out visitor and a member nothing of a hidden post" do
        viewers.each do |who, user|
          [@jailed, @deleted].each do |post|
            assert_empty json_ids(artist_commentaries_path, user, search: { post_id: post.id }), "#{who}, post ##{post.id}"
            assert_empty json_ids(artist_commentary_versions_path, user, search: { post_id: post.id }), "#{who}, post ##{post.id}"
            assert_equal 404, status_of(post_artist_commentary_path(post), user), "#{who}, post ##{post.id}"
            assert_equal 404, status_of(artist_commentary_path(post.artist_commentary), user), "#{who}, post ##{post.id}"
            assert_equal 404, status_of(artist_commentary_version_path(ArtistCommentaryVersion.where(post_id: post.id).first), user), "#{who}, post ##{post.id}"
          end
          rows = json_rows(artist_commentaries_path, user, search: { original_description_ilike: "*thread 12345*" })
          assert_equal [@visible.id], rows.pluck("post_id"), who
        end
      end

      should "still answer for a visible post, and an admin for an ordinary deletion but not a jailing" do
        assert_equal 200, status_of(post_artist_commentary_path(@visible), @member)
        assert_equal 200, status_of(post_artist_commentary_path(@deleted), @admin)
        assert_not_empty json_ids(artist_commentaries_path, @admin, search: { post_id: @deleted.id })
        assert_equal 404, status_of(post_artist_commentary_path(@jailed), @admin)
        assert_empty json_ids(artist_commentaries_path, @admin, search: { post_id: @jailed.id })
      end
    end

    context "flags, mod actions, events, favorites and votes" do
      should "show a signed-out visitor and a member nothing of a hidden post" do
        viewers.each do |who, user|
          flags = json_rows(post_flags_path, user, limit: 100)
          assert_not_includes flags.pluck("post_id"), @jailed.id, who
          assert_not_includes flags.pluck("post_id"), @deleted.id, who
          assert flags.none? { |f| f["reason"].to_s.include?("troll jail") }, who
          assert_equal 404, status_of(post_flag_path(@jailed.flags.first), user), who

          actions = json_rows(mod_actions_path, user, limit: 100)
          assert actions.none? { |a| a["description"].to_s.include?("##{@jailed.id}") }, who
          assert actions.none? { |a| a["description"].to_s.include?("##{@deleted.id}") }, who

          events = json_rows(post_events_path, user, limit: 100)
          assert_not_includes events.pluck("post_id"), @jailed.id, who
          assert_equal 404, status_of(post_events_path, user, search: { post_id: @jailed.id }), who
          assert_equal 404, status_of(post_post_events_path(@jailed), user), who

          favs = json_rows(favorites_path, user, search: { user_id: @fan.id })
          assert_equal [@visible.id], favs.pluck("post_id"), who
          assert_equal 404, status_of(favorites_path, user, search: { post_id: @jailed.id }), who

          votes = json_rows(post_votes_path, user, limit: 100)
          assert_not_includes votes.pluck("post_id"), @jailed.id, who
        end
      end

      # Review 2026-10-08: a write door that takes a post id answered a hidden
      # post as a found one -- POST /favorites.json with its whole JSON, md5
      # and source -- and filed the row. ApplicationController#authorize asks
      # Post#writable_by? of every record a write names.
      should "refuse a member's favorite or vote on a hidden post, as on a missing one" do
        [@jailed, @deleted].each do |post|
          post_auth favorites_path(format: :json), @member, params: { post_id: post.id }
          assert_response 404, post.tag_string
          assert_not_includes response.body, post.md5
          post_auth post_post_votes_path(post_id: post.id, format: :json), @member, params: { score: 1 }
          assert_response 404, post.tag_string
        end
        assert_equal 0, Favorite.where(user: @member).count
        assert_equal 0, PostVote.where(user: @member).count
        post_auth favorites_path(format: :json), @member, params: { post_id: @visible.id }
        assert_response :success
      end

      # Second review, 2026-10-08: an AI tag names its post through the
      # media asset, which the row rule keyed on belongs_to :post missed.
      should "not list a hidden post's AI tags to a member" do
        tag = Tag.find_or_create_by_name("doors_ai_guess")
        [@jailed, @deleted, @visible].each { |post| AITag.create!(media_asset: post.media_asset, tag: tag, score: 80) }
        listed = ->(user) { json_rows(ai_tags_path, user, search: { tag_id: tag.id }, limit: 100).pluck("media_asset_id").sort }
        assert_equal [@visible.media_asset.id], listed.call(@member)
        assert_equal [@deleted, @visible].map { |post| post.media_asset.id }.sort, listed.call(@admin)
      end

      should "show an admin an ordinary deletion's rows, and none of a jailing's" do
        assert_includes json_rows(post_flags_path, @admin, limit: 100).pluck("post_id"), @deleted.id
        assert_not_includes json_rows(post_flags_path, @admin, limit: 100).pluck("post_id"), @jailed.id
        assert json_rows(mod_actions_path, @admin, limit: 100).any? { |a| a["description"].to_s.include?("##{@deleted.id}") }
        assert json_rows(mod_actions_path, @admin, limit: 100).none? { |a| a["description"].to_s.include?("##{@jailed.id}") }
        assert_includes json_rows(favorites_path, @admin, search: { user_id: @fan.id }).pluck("post_id"), @deleted.id
        assert_not_includes json_rows(favorites_path, @admin, search: { user_id: @fan.id }).pluck("post_id"), @jailed.id
      end
    end

    context "post counts" do
      # A count never confirms ONE hidden post, nor answers a search the
      # estimates do not cover (status:deleted) with what the viewer cannot
      # see. A tag's count is the tag's own (operator, 2026-10-17: "It's a
      # non issue altogether"; PostQuery#estimated_count), so a tag found
      # only on deleted posts counts them. A tag found only on jailed posts
      # is hidden like a creator-hidden one and counts 0 (R3, operator
      # 2026-11-20: "Tag names carried only by jailed posts are hidden like
      # creator-hidden ones").
      should "not confirm a hidden post exists by id, or count deleted ones by status" do
        viewers.each do |who, user|
          assert_equal 0, count_for("id:#{@jailed.id}", user), who
          assert_equal 0, count_for("id:#{@deleted.id}", user), who
          assert_equal 0, count_for(JAIL, user), who
          assert_equal 0, count_for("status:deleted", user), who
          assert_equal Tag.find_by_name("deleted_marker").post_count, count_for("deleted_marker", user), who
          assert_equal 0, count_for("hidden_marker", user), who
          assert_equal 1, count_for("id:#{@visible.id}", user), who
        end
      end

      should "count an ordinary deletion for an admin, and not a jailing" do
        assert_equal 1, count_for("id:#{@deleted.id}", @admin)
        assert_equal 0, count_for("id:#{@jailed.id}", @admin)
      end
    end

    context "related tags" do
      should "not tell a signed-out visitor or a member what jailed posts carry" do
        viewers.each do |who, user|
          user ? get_auth(related_tag_path(format: :json), user, params: { query: JAIL }) : get(related_tag_path(format: :json), params: { query: JAIL })
          assert_response :success
          names = response.parsed_body["related_tags"].map { |t| t.dig("tag", "name") }
          assert_not_includes names, "hidden_marker", who
          assert_equal 0, response.parsed_body["post_count"].to_i, who

          user ? get_auth(related_tag_path(format: :json), user, params: { query: "landscape" }) : get(related_tag_path(format: :json), params: { query: "landscape" })
          assert_response :success
          names = response.parsed_body["related_tags"].map { |t| t.dig("tag", "name") }
          assert_not_includes names, JAIL, who
          assert_not_includes names, "hidden_marker", who
        end
      end

      should "not tell an admin either" do
        get_auth related_tag_path(format: :json), @admin, params: { query: JAIL }
        assert_response :success
        assert_not_includes response.parsed_body["related_tags"].map { |t| t.dig("tag", "name") }, "hidden_marker"
      end
    end

    context "iqdb" do
      should "not look up a hidden post or its media asset, and not return it as a match" do
        viewers.each do |who, user|
          mock_iqdb_matches([{ post_id: @jailed.id, score: 99.0 }, { post_id: @visible.id, score: 95.0 }])
          assert_equal 404, status_of(iqdb_queries_path, user, post_id: @jailed.id), who
          assert_equal 404, status_of(iqdb_queries_path, user, media_asset_id: @jailed.media_asset.id), who

          rows = json_rows(iqdb_queries_path, user, hash: "0" * 32)
          assert_equal [@visible.id], rows.pluck("post_id"), who
        end
      end

      should "match an ordinary deletion for an admin, and not a jailing" do
        mock_iqdb_matches([{ post_id: @jailed.id, score: 99.0 }, { post_id: @deleted.id, score: 95.0 }])
        rows = json_rows(iqdb_queries_path, @admin, hash: "0" * 32)
        assert_equal [@deleted.id], rows.pluck("post_id")
        assert_equal 404, status_of(iqdb_queries_path, @admin, media_asset_id: @jailed.media_asset.id)
      end
    end
  end

  # Under test both visibility switches are relaxed, so the rule has to be
  # inert for the inherited suite -- except for gated tags, which no viewer
  # without sees_restricted_posts is shown in any environment
  # (Post#hidden_as_gated?), but for the account that uploaded the post.
  context "Post.hidden_from under the test defaults" do
    should "hide exactly the gated posts the viewer did not upload, without the flag" do
      member = create(:user)
      gated = create(:post, tag_string: "landscape child")
      own = create(:post, uploader: member, tag_string: "landscape child")
      plain = create(:post, tag_string: "landscape")
      posts = Post.where(id: [gated.id, own.id, plain.id])

      assert_equal [gated.id, own.id].sort, posts.merge(Post.hidden_from(User.anonymous)).pluck(:id).sort
      assert_equal [gated.id], posts.merge(Post.hidden_from(member)).pluck(:id)
      assert_equal [gated.id, own.id].sort, posts.merge(Post.hidden_from(create(:restricted_user))).pluck(:id).sort
      assert_equal [own.id, plain.id].sort, posts.merge(Post.without_hidden_posts(member)).pluck(:id).sort
      assert_equal [gated.id, own.id].sort, posts.merge(Post.hidden_from(create(:gold_user))).pluck(:id).sort
      assert_nil Post.hidden_from(create(:user, sees_restricted_posts: true))
    end
  end

  # A post its creator hid (CreatorVisibility, stage 3, 2026-10-08) is one
  # more term in BOTH halves of the rule. The relation must agree with the
  # per-post predicate row for row, for every kind of viewer, including posts
  # hidden for two reasons at once; and a record that names the post is gone
  # with it.
  context "A post its creator hid" do
    setup do
      Danbooru.config.stubs(:deleted_post_visibility_level).returns(User::Levels::ADMIN)
      # @gated is jailed: the jail withholds it on its own, as in production.
      Danbooru.config.stubs(:banished_posts_withheld?).returns(true)
      CreatorPrefixes.reset!
      @bot = create(:builder_user, name: "tunnel")
      @admin = create(:admin_user)
      @maple = create(:user)
      @fan = create(:user)
      @member = create(:user)
      gallery = CreatorGallery.create!(matrix_id: CREATOR.sub("alice", "maple"), slug: "maple-doors", user: @maple)
      tier = CreatorGroup.make!(gallery, name: "41chan_maple_tier_1", tier: 1, by: @maple)
      tier.add_member!(@fan, by: @maple)
      record = ->(post) { FourierPostCreator.create!(post: post, mxid: gallery.matrix_id, recorded_by: @bot.id) && post }
      as(@bot) do
        @plain = create(:post, uploader: @bot, tag_string: "landscape")
        @grouped = record.call(create(:post, uploader: @bot, tag_string: "landscape cv_doors"))
        @closed = record.call(create(:post, uploader: @bot, tag_string: "landscape cv_doors"))
        @gated = record.call(as_the_jail { create(:post, uploader: @bot, tag_string: "landscape #{JAIL}") })
        @deleted = record.call(create(:post, uploader: @bot, tag_string: "landscape cv_doors"))
        # Gate 1 on its own (no creator controls it), a member's own gated
        # upload, and a gated post the creator's group opens to @fan.
        @child = create(:post, uploader: @bot, tag_string: "landscape child")
        @own_child = create(:post, uploader: @member, tag_string: "landscape child")
        @widened = record.call(create(:post, uploader: @bot, tag_string: "landscape child"))
      end
      gallery.set_default_audience!("groups", by: @maple, group_ids: [tier.id])
      CreatorPostAudience.set!(@closed, gallery: gallery, audience: "private", by: @maple)
      @deleted.delete!("ordinary deletion", user: @admin)
      @posts = [@plain, @grouped, @closed, @gated, @deleted.reload, @child, @own_child, @widened]
      CreatorVisibility.forget!
    end

    teardown { CreatorPrefixes.reset! }

    should "agree row for row: the relation and the per-post rule" do
      [nil, User.anonymous, create(:restricted_user), @member, @fan, @maple, @bot, @admin, create(:banned_user), create(:moderator_user)].each do |user|
        hidden = Post.hidden_from(user)
        by_relation = hidden ? Post.where(id: @posts.map(&:id)).merge(hidden).pluck(:id).sort : []
        by_post = @posts.select { |post| post.hidden_from?(user) }.map(&:id).sort
        assert_equal by_post, by_relation, user&.name || "nil"
      end
      assert_equal [@grouped.id, @closed.id, @gated.id, @deleted.id, @child.id, @widened.id].sort, @posts.select { |p| p.hidden_from?(@member) }.map(&:id).sort
      assert_equal [@closed.id, @gated.id, @deleted.id, @child.id, @own_child.id].sort, @posts.select { |p| p.hidden_from?(@fan) }.map(&:id).sort
    end

    # Asked through artist commentaries, which live on the posts' own
    # connection: post versions live behind the archive connection, whose
    # test transaction cannot see the posts this setup creates.
    should "take the records that name it with it" do
      as(@bot) { create(:artist_commentary, post: @grouped, original_title: "", original_description: ATTRIBUTION, translated_title: "", translated_description: "") }
      assert_empty json_ids(artist_commentaries_path, @member, search: { post_id: @grouped.id })
      assert_not_empty json_ids(artist_commentaries_path, @fan, search: { post_id: @grouped.id })
      assert_equal 0, count_for("id:#{@closed.id}", @fan)
      assert_equal 1, count_for("id:#{@closed.id}", @maple)
    end
  end

  # F-B10. An earlier version of a VISIBLE post can still carry a private
  # creator tag (FourierPrivateTagCleanup removed it from tag_string through an
  # ordinary, versioned edit, so the version before that edit holds it). The
  # creator decides who sees private data (operator ruling 2026-09-29); there
  # is no admin bypass.
  context "A visible post whose history holds a private creator tag" do
    setup do
      @first_version = PostVersion.maximum(:id).to_i
      # "tunnel": creator tags are locked to the posting accounts (CreatorPrefixes).
      @bot = create(:builder_user, name: "tunnel")
      @admin = create(:admin_user)
      @member = create(:user)
      as(@bot) { @post = create(:post, uploader: @bot, tag_string: "41chan_alice landscape #{SECRET}") }
      FourierTagSource.record_partition!(@post, { creator: [SECRET], auto: %w[landscape] }, @bot)
      FourierPostCreator.create!(post: @post, mxid: CREATOR, recorded_by: @bot.id)
      FourierPrivateTagCleanup.apply!(FourierPrivateTagCleanup.plan, user: @admin)
      assert_not_includes @post.reload.tag_array, SECRET, "fixture: the tag left tag_string"
    end

    should "be withheld from the version history for anyone but the creator" do
      [nil, @member, @admin].each do |user|
        rows = own(json_rows(post_versions_path, user, search: { post_id: @post.id }))
        assert_equal 2, rows.size, user&.name || "anonymous"
        assert_not_includes rows.to_json, SECRET, user&.name || "anonymous"
      end
    end

    should "not be findable by searching the history for it" do
      [nil, @member, @admin].each do |user|
        assert_empty own(json_rows(post_versions_path, user, search: { changed_tags: SECRET })), user&.name || "anonymous"
        assert_empty own(json_rows(post_versions_path, user, search: { tag_matches: SECRET })), user&.name || "anonymous"
        # A wildcard can match a private name it does not spell out.
        assert_empty own(json_rows(post_versions_path, user, search: { tag_matches: "#{SECRET[0, 4]}*" })), user&.name || "anonymous"
      end
    end

    # 2026-10-13: the guard scanned EVERY private creator tag on every history
    # search, and on production that passed the 12 s statement timeout --
    # sampling's removed_tags_include_any=troll_jail answered 500. A search
    # can find a private tag only by naming it (or by a wildcard), so a search
    # for other names leaves the post searchable; its rows still carry no
    # private tag (redact_private_tags).
    should "leave the post findable by a search for a name that is not private, redacted" do
      [nil, @member, @admin].each do |user|
        rows = own(json_rows(post_versions_path, user, search: { added_tags_include_any: "landscape" }))
        assert_not_empty rows, user&.name || "anonymous"
        assert_not_includes rows.to_json, SECRET, user&.name || "anonymous"
      end
    end

    # A history search answers as though it ran over the rows the viewer is
    # shown: version by version, never by dropping the whole post. Dropping
    # it made the guard itself confirm a guess -- a search for a tag the post
    # visibly changed and a guessed name lost the post exactly when the guess
    # was a withheld prompt term -- and hid a person's own later add of it.
    should "answer a search by the rows it shows, never by dropping the post" do
      ids = ->(user, **search) { own(json_rows(post_versions_path, user, search: search)).pluck("id").sort }
      first = @post.versions.order(:id).first
      [nil, @member, @admin].each do |user|
        label = user&.name || "anonymous"
        assert_includes ids.call(user, any_changed_tags: "landscape #{SECRET}"), first.id, label
        assert_equal ids.call(user, any_changed_tags: "landscape not_a_prompt_term"), ids.call(user, any_changed_tags: "landscape #{SECRET}"), label
      end

      as(@member) { @post.update!(tag_string: "#{@post.tag_string} #{SECRET}") }
      readded = @post.versions.order(:id).last
      [nil, @member, @admin].each do |user|
        assert_equal [readded.id], ids.call(user, changed_tags: SECRET), user&.name || "anonymous"
      end
    end

    # A part of a name finds the name: tag_matches with no "*" is a substring
    # search, and the per-tag regexes match within a name. Each is judged
    # against every private name it could match, never as a name of its own.
    # A pattern over the whole tag string can match ACROSS names, so no
    # private name can be judged against it, and it is not offered at all.
    should "not be findable by part of its name" do
      [nil, @member, @admin].each do |user|
        label = user&.name || "anonymous"
        assert_empty own(json_rows(post_versions_path, user, search: { tag_matches: SECRET[0, 4] })), label
        assert_empty own(json_rows(post_versions_path, user, search: { tag_matches: "*landscape*#{SECRET[0, 3]}*" })), label
        assert_empty own(json_rows(post_versions_path, user, search: { any_added_tag_matches_regex: "^#{SECRET[0, 4]}" })), label
        assert_empty own(json_rows(post_versions_path, user, search: { any_removed_tag_matches_regex: "^#{SECRET[0, 4]}" })), label
        %i[tags_regex tags_not_regex tags_like tags_ilike tags_not_like tags_not_ilike tags_matches tags_not_eq].each do |key|
          assert_equal 422, status_of(post_versions_path, user, search: { key => "*#{SECRET[0, 4]}*" }), "#{key} #{label}"
          assert_match(/changed_tags/, response.parsed_body["message"], "#{key} #{label}: the refusal names what to use")
          assert_not_includes response.body, SECRET, "#{key} #{label}"
        end
      end
    end

    should "still be shown to the creator" do
      get post_versions_path, params: { search: { post_id: @post.id }}, as: :json, headers: { "X-Fourier-Identity" => CREATOR }
      assert_response :success
      assert_includes own(response.parsed_body).to_json, SECRET

      get post_versions_path, params: { search: { changed_tags: SECRET }}, as: :json, headers: { "X-Fourier-Identity" => CREATOR }
      assert_response :success
      assert_equal 2, own(response.parsed_body).size
    end
  end

  # F-B9. An error page's backtrace names the line that raised, so two raise
  # sites -- "hidden" and "no such post" -- answered differently to anyone who
  # read it. Measured on production 2026-10-01: /posts/413157.json carried
  # posts_controller.rb:50.
  context "An error response" do
    setup { Danbooru.config.stubs(:error_backtraces_public?).returns(false) }

    should "carry no backtrace for a signed-out visitor or a member" do
      [nil, create(:user)].each do |user|
        user ? get_auth(post_path(0, format: :json), user) : get(post_path(0, format: :json))
        assert_response 404
        assert_predicate response.parsed_body["backtrace"], :blank?, response.body

        user ? get_auth(root_path, user, params: { cause_error: 500 }) : get(root_path, params: { cause_error: 500 })
        assert_response 500
        assert_no_match(/\.rb:\d+/, response.body)
      end
    end

    should "still carry it for an admin" do
      get_auth post_path(0, format: :json), create(:admin_user)
      assert_response 404
      assert_not_empty response.parsed_body["backtrace"]
    end

    should "answer a hidden post and a missing one identically" do
      Danbooru.config.stubs(:deleted_post_visibility_level).returns(User::Levels::ADMIN)
      Danbooru.config.stubs(:banished_posts_withheld?).returns(true)
      hidden = as(create(:user)) { as_the_jail { create(:post, tag_string: "landscape #{JAIL}") } }
      get post_path(hidden, format: :json)
      gone = response.body
      get post_path(0, format: :json)
      assert_equal gone, response.body
    end
  end
end
