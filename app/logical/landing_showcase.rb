# frozen_string_literal: true

# Picks what the landing page shows off, grouped into the categories the
# carousel's segmented control switches between.
#
# Several orderings rather than one, because a carousel of nothing but the
# newest uploads is a picture of the last hour and one of nothing but the
# highest-scoring is the same twelve images forever. The categories are named
# for what they are, so a visitor can tell which they are looking at.
#
# Everything is viewer-scoped, at the source. A row's posts come from the
# viewer's own search -- PostQuery#with_implicit_metatags under the request's
# safe mode, the chokepoint the gallery uses -- so the database returns only
# posts this viewer may list: safe mode's for a signed-out visitor, no deleted,
# gated, hidden or Matrix-room-withheld posts beyond their access. A row asked
# for ten gets ten when ten exist. Until 2026-12-05 the query skipped the
# implicit metatags and fetched eighty of any rating, and a filter discarded
# what the viewer could not see afterwards; a signed-out row whose newest
# eighty posts were all explicit came back empty.
#
# LandingShowcase.showable? still judges every slide, for what a search
# cannot say (a picture or a video, a jailing whose delete half failed) and
# for the error page's pictures, which have no search. Slides also carry the
# blacklist attributes -- a showcase is the worst possible place to be shown
# something the viewer asked never to see.
class LandingShowcase
  PER_CATEGORY = 10
  # How many candidates to fetch per wanted post. The search already holds
  # only posts this viewer may see, so this covers only what showable? judges
  # beyond it: a post that is neither a picture nor a video, a jailed tag on
  # a post that is not deleted.
  FETCH_WIDTH = 2

  QUERY_TIMEOUT_SECONDS = 3

  attr_reader :viewer

  # `posts`: the posts the caller will ask #slide_for about, when they are
  # not this showcase's own categories (CreatorGalleryLayout draws a creator's
  # bands through the same slides). The artist and blacklist projections are
  # gathered over them in one query each, as over the categories' posts.
  def initialize(viewer:, posts: nil)
    @viewer = viewer
    @all_posts = posts
  end

  # @return [Array<Hash>] one entry per category: { key:, label:, slides: [...] }.
  #   Categories with nothing to show are dropped rather than rendered empty --
  #   a segment that switches to a blank panel is worse than one that is absent.
  def categories
    @categories ||= specs.filter_map do |spec|
      # A blog row's slides are the blog's posts, not booru posts; they never
      # pass through category_posts, whose posts the artist and blacklist
      # projections below load in bulk and would choke on.
      slides = if spec.kind == "blog"
        LandingBlogCache.posts.first(spec.wanted_posts).map { |post| blog_slide_for(post) }
      else
        category_posts[spec.key].to_a.map { |post| slide_for(post) }
      end
      next if slides.blank?

      # `visible` is how many the belt should show at once, or nil for its own
      # default -- see LandingCategory#visible_slides for what nil means.
      { key: spec.key, label: spec.label, visible: spec.visible_slides, slides: slides }
    end
  end

  delegate :any?, to: :categories

  # Visible to THIS viewer -- THE GATE, as a class method so it is ONE rule.
  #
  # The hero band asks it for every slide (#showable? below delegates), and
  # the error page's pictures ask it as the signed-out visitor and as the
  # viewer in front of them (ErrorPagePicture; operator, 2026-10-11: reuse
  # the hero band's mechanic). A second copy of these lines would be a second
  # gate that drifts; a rule added here reaches both.
  #
  # Post#visible? already asks all three questions (safe mode, level, ban), so
  # repeating them here was redundant -- and worse than redundant: those repeats
  # were called without a viewer, which makes them fall back to the CurrentUser
  # thread-global. Outside a request that is nil, they raise, and the rescue
  # turned the exception into "nothing is showable", so the landing page came
  # back empty with no error anywhere. It failed only where CurrentUser was not
  # set, which is every context except the one it was tried in.
  def self.showable?(post, viewer)
    return false unless post.is_image? || post.is_video?
    # Deleted posts never belong in a showcase, whoever is looking.
    #
    # Post#visible? asks about safe mode, level and bans; it does NOT ask about
    # is_deleted, and the error page asks this of posts no search found. Before
    # the rows searched through with_implicit_metatags (2026-12-05) the query
    # did not compensate either, so a deleted post was excluded only when a gated
    # tag happened to trip levelblocked? -- true for troll_jail and an
    # anonymous viewer, false for an ordinary deletion, and false for anyone
    # who can see deleted posts. The operator, at level 60, saw exactly that:
    # jail an image and it stays in the carousel for them.
    #
    # Checked against the tag as well as the flag, matching
    # PostSurface#jailed?, so a jailing whose delete half failed is
    # still kept out.
    return false if post.is_deleted?
    return false if post.has_tag?(Danbooru.config.troll_jail_tag)
    # A released post keeps its banished tag, and nobody but the pipeline is
    # shown one anywhere (Post#hidden_as_banished?).
    return false if post.hidden_as_banished?(viewer)
    # Everything Post#hidden_from? withholds -- a post under a creator prefix
    # hidden from this viewer included (aichan_, 2026-10-07). The rows' search
    # leaves these out already; the error page's pictures and a cached list
    # built for another viewer meet them here.
    return false if post.hidden_from?(viewer)

    post.visible?(viewer)
  end

  # One post as a belt slide. Public because a creator gallery's bands are
  # drawn as these same slides (CreatorGalleryLayout), not a second copy.
  def slide_for(post)
    {
      id: post.id,
      url: Rails.application.routes.url_helpers.post_path(post),
      src: media_url(post),
      # The small variant, for every cell that is not the focused one.
      #
      # `src` is large_file_url -- an 850px sample for anything wider than
      # that. A belt cell off the focus renders at a fraction of its width and
      # shrinks further toward the edges, so fetching the sample for all of
      # them was tens of times the bytes needed to draw them, and it showed as
      # thumbnails arriving late. The focused cell still gets the sample.
      thumb: thumb_url(post),
      # The full-size picture, for a slide drawn wider than the sample: the
      # creator page's banner and the ground behind it span the whole window,
      # and an 850px sample stretched across that came out pixelated
      # (operator, 2026-11-07). nil when there is none, and the caller draws
      # what it drew before. On every slide, not only the banner's: the editor
      # knows a post by the first slide it is handed for it, hero slides first
      # (CreatorGalleryComponent#editor_data), so a banner post that is also
      # in the hero band is known by its hero slide.
      full: full_url(post),
      w: post.image_width,
      h: post.image_height,
      # Videos are real posts and belong in the showcase, but they are not
      # <img> content -- rendering one as an image is a guaranteed broken frame
      # regardless of whether the viewer may load it.
      kind: media_kind(post),
      creator: creator_for(post),
      platform: platform_for(post),
      # Same contract as the gallery cards; see FourierTagSource.blacklist_tags_for
      # for why the tags are the gated projection and not the tag string.
      tags: blacklist_tags[post].to_a.join(" "),
      rating: post.rating,
      flags: post.status_flags,
      score: post.score,
      uploader_id: post.uploader_id,
    }
  end

  # Each promoted gallery (CreatorGallery.landing_promoted, in its order)
  # with its hero band as the gallery's own page draws it for this viewer
  # (operator, 2026-10-23): the row and the cards grant a signed-out viewer
  # exactly what the gallery does -- those posts, eligible and fitting the
  # band's tags. A gallery that fails to draw is logged and has none.
  #
  # @return [Hash{CreatorGallery => Array<Post>}]
  def promoted_heroes
    @promoted_heroes ||= CreatorGallery.landing_promoted.to_h do |gallery|
      [gallery, CreatorGalleryLayout.new(gallery).hero_posts(viewer)]
    rescue StandardError => e
      DanbooruLogger.log(e, category: "promoted", gallery: gallery.id)
      [gallery, []]
    end
  end

  # The Promoted Creators cards: each promoted gallery with its picture, the
  # first post of its hero band as drawn (#promoted_heroes) as a slide -- the
  # blacklist's attributes with it -- or nil when the band draws nothing.
  #
  # @return [Hash{CreatorGallery => Hash, nil}]
  def promoted_cards
    @promoted_cards ||= begin
      firsts = promoted_heroes.transform_values(&:first)
      slides = LandingShowcase.new(viewer: viewer, posts: firsts.values.compact)
      firsts.transform_values { |post| post && slides.slide_for(post) }
    end
  end

  private

  # THE CATEGORIES, ONCE: the rows the landing console shows, enabled ones only.
  #
  # LandingCategory.configured, the same list the console edits, so the page
  # and the console cannot disagree. This read only the database rows, which
  # disagreed twice: a default row with no record yet was on the console and
  # missing from the page, and an admin who turned EVERY row off was shown the
  # defaults instead of nothing. Ties now break by key on both.
  #
  # Memoized because this is read twice per render -- here and in
  # #category_posts.
  #
  # The fallback is the same bargain the "new" row's used to strike: the front
  # page staying UP matters more than it being current, and a boot that reaches
  # traffic before the migration has run must not serve a blank site. The
  # failure is logged rather than swallowed. A database with no rows yields
  # the defaults through `configured` itself, so the empty case needs no branch.
  def specs
    @specs ||= LandingCategory.configured.select(&:enabled?)
  rescue StandardError => e
    DanbooruLogger.log(e, context: "landing_categories")
    LandingCategory::DEFAULTS.map { |d| LandingCategory.new(d) }.select(&:enabled)
  end

  # Posts per category, fetched once. Blog rows hold no booru posts and are
  # not here.
  #
  # Deliberately separate from slide building. Slides need the blacklist tag
  # projection, which needs every post on the page in ONE query -- so if slide
  # building were what produced the posts, asking for the tags would re-enter
  # this method and recurse. Gather first, then render.
  def category_posts
    @category_posts ||= specs.reject { |spec| spec.kind == "blog" }.to_h do |spec|
      # A creators row takes at least one per creator; see LandingCategory#wanted_posts.
      [spec.key, posts_for_spec(spec).uniq(&:id).first(spec.wanted_posts)]
    end
  end

  # Dispatch on KIND, not on a key. A key is an identifier an admin picked; the
  # kind is what the row actually is, and the four keys that exist today are
  # not the only ones that ever will.
  def posts_for_spec(spec)
    return promoted_creator_posts if spec.kind == "galleries"

    queries = spec.queries
    return [] if queries.empty?
    return posts_for(queries.first) if queries.length == 1

    # MORE THAN ONE QUERY IS NOT A REQUEST-PATH JOB. Twenty artist tags is
    # twenty searches, each with its own timeout, on the page the bare domain
    # serves to everyone -- that is not a slow page, it is an outage with a
    # spinner on it. The searches live in LandingShowcaseRefreshJob and this
    # reads what they left: a list of ids, loaded in ONE bounded query with no
    # text search in it.
    #
    # A cold cache yields an empty row, dropped the way any empty row is, and a
    # job. It fills itself in on the next render rather than making this one
    # pay for it.
    posts_by_id(LandingShowcaseCache.candidate_ids(spec, signed_out: signed_out_draw?))
  end

  # The signed-out visitor's draw: the cache keeps a list that is their own
  # search (LandingShowcaseCache, signed_out_ids), so nothing in it is
  # discarded. Every other viewer reads the list built without safe mode, and
  # showable? decides per slide, so a restricted post reaches a viewer it is
  # granted to.
  def signed_out_draw?
    viewer.is_anonymous? && CurrentUser.safe_mode?
  end

  # Load cached candidates, IN THE ORDER THE JOB CHOSE.
  #
  # `where(id: ids)` returns database order, which would throw away the
  # round-robin the job did -- the property that gives every featured creator a
  # slide before anyone gets a second. Rebuilt by index here rather than sorted
  # in SQL, because the order is a list the job produced and not a column.
  def posts_by_id(ids)
    return [] if ids.empty?

    by_id = Post.where(id: ids).includes(:media_asset, :uploader).index_by(&:id)
    ids.filter_map { |id| by_id[id] }.select { |post| showable?(post) }
  rescue StandardError => e
    DanbooruLogger.log(e, context: "landing_showcase_candidates")
    []
  end

  def posts_for(query)
    # The viewer's own search (PostQuery#with_implicit_metatags), under the
    # request's safe mode, as PostSets::Post builds the gallery's: the database
    # returns what this viewer may see, and nothing is fetched to be discarded.
    PostQuery.normalize(query, current_user: viewer, safe_mode: CurrentUser.safe_mode?).with_implicit_metatags
             # Paged for the viewer this class is handed (posts_with_timeout passes the
             # query's user to paginate), and exempt from the browsing tier BY NAME:
             # the hero band is the anonymous draw (operator, 2026-10-08), and capped
             # at 20 its signed-out rows would run short (PaginationExtension::TIER_EXEMPT).
             # The row keeps a minimum of ten (operator, 2026-09-07).
             #
             # This is also what makes the row behave as a queue: ordered newest
             # first, a new post enters at the front and the tenth falls off the back,
             # so what is on screen only changes when something new arrives to replace
             # it. Nothing shuffles on its own.
             # :uploader as well as :media_asset -- creator_for falls back to the
             # uploader's name for any post with no artist tag, which was a second
             # query per post behind the first.
             # QUERY_TIMEOUT_SECONDS is WIRED now. It was declared and read nowhere,
             # so the timeout actually in force was current_user.statement_timeout --
             # 3s for an anonymous visitor but 9s for platinum and 60s in development,
             # which is not a cap on the front page, it is a cap on most of it.
             # count: nil -- a row has one page and no paginator, so nothing reads a count.
             .posts_with_timeout(PER_CATEGORY * FETCH_WIDTH, timeout: QUERY_TIMEOUT_SECONDS * 1_000, count: nil,
                                                             includes: [:media_asset, :uploader], tier_exempt: :hero_band)
             .select { |post| showable?(post) }
  rescue StandardError => e
    # The landing page is the first thing a stranger sees, so one bad category
    # must not be the difference between a showcase and an error page. But it is
    # REPORTED, not swallowed: a blanket rescue with nothing behind it buys a
    # silent outage, not resilience.
    DanbooruLogger.log(e, query: query)
    []
  end

  # The work PROMOTED creators chose to put forward: their hero band, in their own order.
  #
  # THE FLAG IS promoted_at, not featured_at. They are different columns for
  # different things and the names point the wrong way round: promoted_at is
  # this row, and featured_at is parked for pinning a gallery to the artist-tag
  # row later. See CreatorGallery.
  def promoted_creator_posts
    # ONE rule, on the model. This said `promoted.limit(6)` while the
    # controller excluded the current feature before limiting, so the two rows
    # could show different galleries. See CreatorGallery.landing_promoted.
    interleave(promoted_heroes.values.map { |posts| posts.first(3) })
  end

  # ROUND-ROBIN, not concatenate.
  #
  # This took three posts from each gallery and joined them end to end, then
  # the caller cut the result to ten. Six promoted galleries therefore gave
  # 3 + 3 + 3 + 1 + 0 + 0: the last two contributed NOTHING, however good their
  # work, purely for being promoted least recently. Taking one from each in
  # turn gives every promoted creator a slide before anyone gets a second.
  def interleave(groups)
    out = []
    index = 0
    while out.length < PER_CATEGORY && groups.any? { |g| g.length > index }
      groups.each do |g|
        break if out.length >= PER_CATEGORY

        out << g[index] if g[index]
      end
      index += 1
    end
    out
  end

  # The gate for this showcase's viewer; see LandingShowcase.showable?.
  def showable?(post)
    self.class.showable?(post, viewer)
  end

  # A blog post as a slide. A DIFFERENT SHAPE from #slide_for, on purpose and
  # marked by `kind: "blog"`: no tags, rating, score or uploader, because it
  # is not a booru post, and so no blacklist pool item (_pool_item skips it).
  # The id is a string -- "blog-" and a slug held to [a-z0-9-] -- so it can
  # never equal a post id, and it is safe inside the selector the carousel
  # builds from it. Links are absolute (LandingBlogCache made them so): the
  # blog is another origin, and a root-relative link would land on the booru.
  def blog_slide_for(post)
    {
      id: "blog-#{post[:slug]}",
      kind: "blog",
      url: post[:url],
      src: post[:image],
      thumb: nil,
      w: nil,
      h: nil,
      title: post[:title],
      author: post[:author],
      blurb: post[:blurb],
      date: post[:date],
      alt: post[:image_alt],
    }
  end

  # Who made it. The artist tag is what this site calls a Creator, so it is the
  # answer when there is one; the uploader is the fallback, because "created by
  # nobody" is not a sentence worth rendering.
  #
  # `tag` is the artist tag itself, so the carousel can draw the creator as
  # their artist pill with its activity lamp; nil for the uploader fallback,
  # which is an account, not a tag, and stays a plain name.
  def creator_for(post)
    artist = post.tag_array.find { |name| artist_names.include?(name) }
    return { name: artist.tr("_", " "), url: routes.posts_path(tags: artist), tag: artist } if artist

    { name: post.uploader.name, url: routes.user_path(post.uploader_id), tag: nil }
  end

  # WHICH TAG NAMES ON THIS PAGE ARE ARTISTS, IN ONE QUERY FOR THE WHOLE PAGE.
  #
  # creator_for used to ask `post.tags`, which is `Tag.where(name: tag_array)`
  # (post.rb:353-355) -- a fresh round trip PER POST, up to forty of them on
  # the page the bare domain serves to everyone. That is the shape of query
  # load this site has already been hurt by: the booru exhausted Postgres
  # max_connections once, and the media gate's unindexed scans through a small
  # pool once left every thumbnail sitting for four seconds.
  #
  # One IN query over the union of every tag name on the page, returning names
  # only. Memoized beside blacklist_tags, which gathers over the same set for
  # the same reason.
  #
  # IT ALSO MAKES THE ANSWER DETERMINISTIC, which the old one was not: a post
  # with two artist tags got whichever `Tag.where` happened to return first,
  # and that is database order, not tag order. This takes the first in the
  # post's own tag_array, so the same post names the same creator every time.
  def artist_names
    @artist_names ||= begin
      names = all_posts.flat_map(&:tag_array).uniq
      names.empty? ? Set.new : Tag.where(name: names, category: Tag.categories.artist).pluck(:name).to_set
    end
  end

  # Where it was posted. `key` is a stable slug so a per-platform logo can be
  # hung off it later without the name (which is display text, and may be
  # retitled) becoming an identifier.
  def platform_for(post)
    source = post.source.to_s
    return nil if source.blank?
    # Matrix media is addressed by mxc:// URI, which no generic URL parser names.
    return { name: "Matrix", key: "matrix" } if source.start_with?("mxc://")

    name = Source::URL.site_name(source)
    name = Addressable::URI.parse(source).host if name.blank?
    return nil if name.blank?

    { name: name.to_s, key: name.to_s.parameterize }
  rescue StandardError
    nil
  end

  def media_kind(post)
    return "video" if post.is_video?
    return "image" if post.is_image?

    "other"
  end

  def media_url(post)
    post.large_file_url
  rescue StandardError
    nil
  end

  # The original for an image. A video's original is the video, which an
  # <img> cannot draw, so its largest still.
  def full_url(post)
    return post.file_url if post.is_image?
    return nil unless post.media_asset.has_variant?(:"720x720")

    post.media_asset.variant(:"720x720").file_url
  rescue StandardError
    nil
  end

  # nil when there is no small variant to have -- the caller falls back to src,
  # which is what a post with no variants had to use anyway.
  def thumb_url(post)
    return nil unless post.media_asset.has_variant?(:"360x360")

    post.media_asset.variant(:"360x360").file_url
  rescue StandardError
    nil
  end

  def blacklist_tags
    @blacklist_tags ||= FourierTagSource.blacklist_tags_for(all_posts, viewer)
  end

  def all_posts
    @all_posts ||= category_posts.values.flatten.uniq(&:id)
  end

  def routes
    Rails.application.routes.url_helpers
  end
end
