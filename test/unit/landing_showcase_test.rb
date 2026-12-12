require "test_helper"

# The landing carousel's "new" row shows FRESH DEGEN and nothing else
# (operator, 2026-09-06). Before this, the row was `order:id_desc`, which
# ranks by post record rather than by picture: an archive backfill was "new"
# even when the image was years old, and a backfill run drowned the live
# capture the row exists to show.
class LandingShowcaseTest < ActiveSupport::TestCase
  BOARD = "https://boards.4chan.org/b/thread/953493575#p953493576"
  OTHER_BOARD = "https://boards.4chan.org/d/thread/11389948#p11445593"

  # Class level, not inside a context: shoulda runs each `should` block through
  # instance_exec, so a `def` written inside a context is not on the object the
  # block runs against and raises NoMethodError.
  def new_ids(viewer)
    LandingShowcase.new(viewer: viewer).categories
                   .find { |c| c[:key] == "new" }.to_h[:slides].to_a.pluck(:id)
  end

  # The "new" row as a database with no rows yields it. Class level for the
  # reason above -- it was written inside its context on 2026-09-17 and every
  # test that called it raised NameError from then on.
  def new_row
    LandingCategory.new(LandingCategory::DEFAULTS.find { |d| d[:key] == "new" })
  end

  # A board row as the console's Categories form can configure it.
  def board_row(board: "b", fresh_only: true, label: "x")
    LandingCategory.new(key: "new", kind: "board", ordering: "new", board: board, fresh_only: fresh_only, label: label)
  end

  # These were LandingSetting's, which configured the "new" row until the rows
  # moved onto LandingCategory (8b8f06cee). The rules moved with it, and they
  # are asserted where they are now enforced -- LandingSetting holds only the
  # slide speed, and a test of its old #query was a test of code nothing ran.
  context "a board row's configuration" do
    should "assemble a search of two terms whatever is configured" do
      # The panel offers structured choices precisely so this cannot be broken
      # from the UI. Every combination it can produce is checked here.
      [%w[b true], %w[b false], %w[trash true], %w[d false]].each do |board, fresh|
        row = board_row(board: board, fresh_only: fresh == "true")
        assert_operator row.max_terms, :<=, LandingCategory::MAX_TERMS, "#{board}/#{fresh} produced #{row.queries}"
        assert_not_includes row.queries.sole, "order:", "an order term would spend one of the two for nothing"
      end
    end

    should "refuse a board slug that is really a query" do
      assert_not board_row(board: "b -no_train").valid?
      assert_not board_row(board: "/b/").valid?
      assert_not board_row(board: "").valid?
      assert board_row(board: "b").valid?
    end

    should "refuse an empty heading" do
      assert_not board_row(label: "").valid?
    end

    should "exclude archive-sourced posts only when asked" do
      assert_includes board_row(fresh_only: true).queries.sole, "-no_train"
      assert_not_includes board_row(fresh_only: false).queries.sole, "no_train"
    end
  end

  # These moved from LandingShowcase.new_row, which is gone: the row's config
  # lives on LandingCategory now, and so does the rule it has to obey.
  context "the new row's query" do
    should "stay within the two tags an anonymous visitor may search" do
      # The landing page runs as whoever is looking at it, and a logged-out
      # visitor is exactly who it is for. A third term does not narrow the
      # row, it EMPTIES it, and `categories` drops an empty row silently --
      # so the page would simply lose its main feature with no error anywhere.
      assert_operator new_row.max_terms, :<=, LandingCategory::MAX_TERMS,
                      "the new row asks for #{new_row.max_terms} terms; anonymous search allows #{LandingCategory::MAX_TERMS}"
    end

    should "ask for the DEGEN board and exclude archive-sourced posts" do
      q = new_row.queries.sole
      assert_includes q, "boards.4chan.org/b/", "the row is /b/, which is the DEGEN generals"
      assert_includes q, "-no_train", "archive-sourced bytes carry no_train; fresh captures do not"
    end

    should "not spend a term on ordering, which is already the default" do
      assert_not_includes new_row.queries.sole, "order:",
                          "newest-first is the default; an order: term costs a filter for nothing"
    end

    should "search each tag SEPARATELY, however many there are" do
      # The whole reason the table exists. Twenty featured artists is twenty
      # one-term searches; one twenty-term search returns nothing for a
      # logged-out visitor and the row vanishes with no error anywhere.
      row = LandingCategory.new(key: "featured", label: "Featured Creators", kind: "tags",
                                ordering: "new", tags: %w[alpha beta gamma delta])
      assert_equal(4, row.queries.length)
      assert_equal(1, row.max_terms)
      assert(row.valid?)
    end
  end

  context "the row itself, against real posts" do
    setup do
      @user = create(:user)
      @fresh = as(@user) { create(:post, source: BOARD) }
      @backfill = as(@user) { create(:post, source: BOARD, tag_string: "no_train") }
      @elsewhere = as(@user) { create(:post, source: OTHER_BOARD) }
    end

    should "show a fresh DEGEN capture" do
      ids = LandingShowcase.new(viewer: User.anonymous).categories
                           .find { |c| c[:key] == "new" }.to_h[:slides].to_a.pluck(:id)
      assert_includes ids, @fresh.id
    end

    should "not show an archive backfill, however new its post id is" do
      # The whole point: @backfill is the NEWEST record of the three by id.
      ids = LandingShowcase.new(viewer: User.anonymous).categories
                           .find { |c| c[:key] == "new" }.to_h[:slides].to_a.pluck(:id)
      assert_not_includes ids, @backfill.id
    end

    should "not show another board" do
      ids = LandingShowcase.new(viewer: User.anonymous).categories
                           .find { |c| c[:key] == "new" }.to_h[:slides].to_a.pluck(:id)
      assert_not_includes ids, @elsewhere.id
    end
  end

  # A jailed or deleted picture must leave the showcase, for EVERY viewer.
  #
  # It did not. showable? asked Post#visible?, which asks about safe mode,
  # level and bans and never about is_deleted; and the query path here skips
  # with_implicit_metatags, so the implicit -status:deleted never applied
  # either. The only thing keeping jailed posts out was levelblocked? tripping
  # on troll_jail being in restricted_tags -- which holds for an anonymous
  # viewer and fails for anyone who can see deleted posts. The operator is
  # level 60: they jailed an image and it stayed in their carousel.
  #
  # Both viewers are asserted deliberately. Testing only the anonymous one
  # would have passed against the broken code.
  context "a post that has been removed" do
    setup do
      @user = create(:user)
      @ok = as(@user) { create(:post, source: BOARD) }
      @deleted = as(@user) { create(:post, source: BOARD) }
      @deleted.update!(is_deleted: true)
      @jailed = as(@user) { as_the_jail { create(:post, source: BOARD, tag_string: Danbooru.config.troll_jail_tag) } }
    end

    should "keep an ordinary post" do
      assert_includes new_ids(User.anonymous), @ok.id
    end

    should "drop a deleted post for an anonymous viewer" do
      assert_not_includes new_ids(User.anonymous), @deleted.id
    end

    should "drop a deleted post for a viewer who is allowed to see deleted posts" do
      # The case that was actually broken in production.
      assert_not_includes new_ids(create(:admin_user)), @deleted.id
    end

    should "drop a jailed post even if the delete half never landed" do
      # PostSurface#jailed? reads the tag rather than the flag for
      # this reason; the showcase now agrees with it.
      assert_not_includes new_ids(create(:admin_user)), @jailed.id
    end
  end

  # ONE GATE, TWO TENANTS (operator, 2026-10-11): the error page's pictures
  # are shown to a signed-out visitor by the same rule as the hero band's
  # slides, so the rule is one class method both ask -- not a copy of it that
  # can drift. Stubbing it shuts the band, which a copy would not.
  context "the gate itself" do
    should "be LandingShowcase.showable?, which the hero band asks for every slide" do
      user = create(:user)
      post = as(user) { create(:post, source: BOARD) }
      assert LandingShowcase.showable?(post, User.anonymous)
      assert_includes new_ids(User.anonymous), post.id

      LandingShowcase.stubs(:showable?).returns(false)
      assert_not_includes new_ids(User.anonymous), post.id
    end
  end

  context "filling the row" do
    setup do
      @user = create(:user)
      # Twelve qualifying posts, with non-qualifying ones interleaved so the
      # showable? filter has something to eat. A window of exactly 2x the
      # target used to come back short -- the live row was showing eight.
      15.times { as(@user) { create(:post, source: BOARD) } }
    end

    should "show a full row when there are enough posts to fill it" do
      slides = LandingShowcase.new(viewer: User.anonymous).categories
                              .find { |c| c[:key] == "new" }.to_h[:slides].to_a
      assert_equal LandingShowcase::PER_CATEGORY, slides.length,
                   "the row must fill to PER_CATEGORY when the posts exist"
    end

    # The hero band is exempt from the browsing tier by name (TIER_EXEMPT):
    # without it a signed-out draw fetches the viewer's page, not 80, and the
    # row runs short whenever the newest few are not showable.
    should "fill the row for a signed-out viewer whatever the browsing cap" do
      Danbooru.config.stubs(:restricted_browsing_per_page).returns(2)
      slides = LandingShowcase.new(viewer: User.anonymous).categories
                              .find { |c| c[:key] == "new" }.to_h[:slides].to_a
      assert_equal LandingShowcase::PER_CATEGORY, slides.length
    end

    should "be newest first, so a new post displaces the oldest rather than reshuffling" do
      slides = LandingShowcase.new(viewer: User.anonymous).categories
                              .find { |c| c[:key] == "new" }.to_h[:slides].to_a.pluck(:id)
      assert_equal slides.sort.reverse, slides, "ids must descend: the row is a queue, not a shuffle"
    end
  end

  # A signed-out viewer browses in safe mode (SessionLoader#accountless_safe_mode?),
  # which shows General and Sensitive and withholds Questionable and Explicit.
  # The row asks the database for what this viewer may see -- the viewer's own
  # search, PostQuery#with_implicit_metatags under the request's safe mode --
  # rather than fetching the newest posts of any rating and discarding the ones
  # a filter refuses afterwards. With the discard, the newest eighty posts all
  # explicit left a signed-out row with nothing in it while ten safe posts sat
  # just behind them.
  context "a signed-out viewer's row" do
    setup do
      @user = create(:user)
      @safe = as(@user) { Array.new(LandingShowcase::PER_CATEGORY + 2) { |i| create(:post, source: BOARD, rating: i.even? ? "g" : "s") } }
      # Eighty: as many as the row used to fetch, so none of the safe posts was in its window.
      @explicit = as(@user) { create_list(:post, 80, source: BOARD, rating: "e") } # rubocop:disable FactoryBot/ExcessiveCreateList
    end

    should "be full, General and Sensitive only, when enough safe posts exist" do
      slides = CurrentUser.set(user: User.anonymous, safe_mode: true) do
        LandingShowcase.new(viewer: User.anonymous).categories
                       .find { |c| c[:key] == "new" }.to_h[:slides].to_a
      end

      assert_equal LandingShowcase::PER_CATEGORY, slides.length, "the row must fill when PER_CATEGORY safe posts exist"
      assert_equal %w[g s], slides.pluck(:rating).uniq.sort
      assert_equal @safe.map(&:id).sort.reverse.first(LandingShowcase::PER_CATEGORY), slides.pluck(:id)
    end

    should "for a signed-in viewer, be the newest posts of every rating as before" do
      member = create(:user)
      slides = CurrentUser.set(user: member, safe_mode: false) do
        LandingShowcase.new(viewer: member).categories
                       .find { |c| c[:key] == "new" }.to_h[:slides].to_a
      end

      assert_equal @explicit.map(&:id).sort.reverse.first(LandingShowcase::PER_CATEGORY), slides.pluck(:id)
    end
  end

  # This asked LandingShowcase.categories, the class method that built the
  # specs in code, and wrote LandingSetting to steer it. Both went with
  # 8b8f06cee: the showcase reads LandingCategory, and a viewer's categories
  # are an instance method that drops a row with nothing in it. So it now
  # proves the whole claim on real posts -- the saved row's heading AND its
  # board, the latter by what the row shows and what it no longer shows.
  context "the showcase" do
    should "take the row from the database, so an admin can change it without a deploy" do
      new_default = LandingCategory::DEFAULTS.find { |d| d[:key] == "new" }
      LandingCategory.create!(new_default.merge(board: "trash", fresh_only: false, label: "From the bin"))
      user = create(:user)
      binned = as(user) { create(:post, source: "https://boards.4chan.org/trash/thread/1#p2") }
      degen = as(user) { create(:post, source: BOARD) }

      row = LandingShowcase.new(viewer: User.anonymous).categories.find { |c| c[:key] == "new" }

      assert_not_nil row, "the new row came back empty, so it did not search /trash/"
      assert_equal "From the bin", row[:label]
      assert_equal ["source:https://boards.4chan.org/trash/*"], LandingCategory.find_by!(key: "new").queries
      assert_includes row[:slides].pluck(:id), binned.id
      assert_not_includes row[:slides].pluck(:id), degen.id, "the default /b/ search is still what ran"
    end
  end

  # The page reads LandingCategory.configured, the same list the console
  # edits. It read only the database rows, so a row with no record vanished
  # from the page while the console showed it, and an admin who turned every
  # row off was shown the defaults instead.
  context "the rows the page reads" do
    should "be the rows the console shows, a row with no record being its default" do
      LandingCategory.create!(LandingCategory::DEFAULTS.find { it[:key] == "new" })
      as(create(:user)) { create(:post, source: BOARD) }

      keys = LandingShowcase.new(viewer: User.anonymous).categories.pluck(:key)
      assert_includes keys, "new"
      assert_includes keys, "favorites", "a row with no record was dropped instead of taking its default"
    end

    should "show nothing when an admin has turned every row off" do
      LandingCategory::DEFAULTS.each { LandingCategory.create!(it.merge(enabled: false)) }
      as(create(:user)) { create(:post, source: BOARD) }

      assert_equal [], LandingShowcase.new(viewer: User.anonymous).categories
    end
  end

  # The Promoted Creators row grants a signed-out viewer what the gallery's
  # own page grants them (operator, 2026-10-23): the hero band's posts as the
  # gallery draws them, so a post gone private or off the band's tags is off
  # the row too.
  context "the promoted creators row" do
    should "draw a promoted gallery's hero band as its own page does" do
      tunnel = create(:contributor_user)
      gallery = CreatorGallery.create!(slug: "maple", matrix_id: "@maple:41chan.net", user: create(:user), promoted_at: 1.hour.ago,
                                       settings: { "hero" => { "tags" => %w[night] }})
      posts = Array.new(3) { |i| as(tunnel) { create(:post, uploader: tunnel, tag_string: (i == 2) ? "day" : "night", rating: "g") } }
      posts.each_with_index do |post, i|
        FourierPostCreator.create!(post: post, mxid: gallery.matrix_id, recorded_by: tunnel.id)
        gallery.creator_gallery_posts.create!(band: "hero", post: post, position: i)
      end
      CreatorPostAudience.set!(posts[0], gallery: gallery, audience: "private", by: gallery.user)

      row = LandingShowcase.new(viewer: User.anonymous).categories.find { it[:key] == "promoted" }
      assert_equal [posts[1].id], row.to_h[:slides].to_a.pluck(:id)
    end
  end

  # The carousel draws the creator as their artist pill with its lamp, so the
  # slide names the TAG, not only the words.
  context "a slide's creator" do
    should "carry the artist tag the carousel draws as a pill" do
      create(:artist_tag, name: "pill_artist")
      as(create(:user)) { create(:post, source: BOARD, tag_string: "pill_artist scenery") }

      slide = LandingShowcase.new(viewer: User.anonymous).categories.find { it[:key] == "new" }[:slides].sole
      assert_equal({ name: "pill artist", tag: "pill_artist" }, slide[:creator].slice(:name, :tag))
    end

    # The creator page's banner spans the window; the 850px sample stretched
    # across it came out pixelated (operator, 2026-11-07).
    should "carry the original as an image's full-size picture" do
      post = as(create(:user)) { create(:post, source: BOARD, tag_string: "scenery") }

      slide = LandingShowcase.new(viewer: User.anonymous).categories.find { it[:key] == "new" }[:slides].sole
      assert_equal post.file_url, slide[:full]
    end

    should "be the uploader, with no tag, when the post names no artist" do
      post = as(create(:user)) { create(:post, source: BOARD, tag_string: "scenery") }

      slide = LandingShowcase.new(viewer: User.anonymous).categories.find { it[:key] == "new" }[:slides].sole
      assert_equal({ name: post.uploader.name, tag: nil }, slide[:creator].slice(:name, :tag))
    end
  end

  # The blog is fourier-domain's, read from its index by LandingBlogCache.
  context "the blog row" do
    should "show the blog's posts as their own kind of slide" do
      turn_on_blog_row
      seed_blog

      row = LandingShowcase.new(viewer: User.anonymous).categories.find { it[:key] == "blog" }
      assert_not_nil row, "the blog row is missing although the blog has been read"
      assert_equal "Blog", row[:label]
      slide = row[:slides].first
      assert_equal "blog-aggregating-a-community", slide[:id]
      assert_equal "blog", slide[:kind]
      assert_equal "https://41chan.net/blog/aggregating-a-community.html", slide[:url]
      assert_equal "https://41chan.net/blog/aggregating-a-community/cover.png", slide[:src]
      assert_equal ["Aggregating a community.", "Saber", "Why every platform fails it.", "2026-06-07", "A crowd"],
                   slide.values_at(:title, :author, :blurb, :date, :alt)
      assert_nil row[:slides].second[:src]
    end

    should "be left off while the blog has not been read" do
      turn_on_blog_row
      assert_nil LandingShowcase.new(viewer: User.anonymous).categories.find { it[:key] == "blog" }
    end

    # Operator, 2026-10-01: deploying must not depend on reviewing the row.
    should "ship off: read, but not shown until it is turned on" do
      seed_blog
      assert_not LandingCategory.configured.find { it.key == "blog" }.enabled?
      assert_nil LandingShowcase.new(viewer: User.anonymous).categories.find { it[:key] == "blog" }
    end

    should "leave every other row's slides in the shape they had" do
      turn_on_blog_row
      seed_blog
      as(create(:user)) { create(:post, source: BOARD) }

      categories = LandingShowcase.new(viewer: User.anonymous).categories
      post_slides = categories.reject { it[:key] == "blog" }.flat_map { it[:slides] }
      blog_slides = categories.find { it[:key] == "blog" }[:slides]
      assert_operator post_slides.size, :>, 0
      assert(post_slides.all? { it[:id].is_a?(Integer) && it.key?(:tags) && it.key?(:rating) && it.key?(:creator) })
      assert(blog_slides.all? { it[:id].start_with?("blog-") && !it.key?(:tags) })
    end

    # "Secondary" (operator, 2026-09-30): once on, never the row the carousel
    # opens on while another row is on. It came second, which assumed Fresh
    # from DEGEN leads; production runs Featured Creators ALONE, last in the
    # order, so ticking Blog made it the opening row. It goes after every row.
    should "come after every other row" do
      assert_equal %w[new favorites promoted featured blog], LandingCategory.configured.map(&:key)

      turn_on_blog_row
      seed_blog
      as(create(:user)) { create(:post, source: BOARD) }

      assert_equal "blog", LandingShowcase.new(viewer: User.anonymous).categories.pluck(:key).last
    end

    should "follow Featured Creators when that is the one row on, as production runs" do
      %w[new favorites promoted].each { |key| LandingCategory.create!(LandingCategory::DEFAULTS.find { it[:key] == key }.merge(enabled: false)) }
      create(:artist_tag, name: "featured_artist")
      as(create(:user)) { create(:post, tag_string: "featured_artist") }
      LandingCategory.create!(LandingCategory::DEFAULTS.find { it[:key] == "featured" }.merge(enabled: true, tags: %w[featured_artist]))
      turn_on_blog_row
      seed_blog

      assert_equal %w[featured blog], LandingShowcase.new(viewer: User.anonymous).categories.pluck(:key)
    end
  end
end
