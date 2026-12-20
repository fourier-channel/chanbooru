# frozen_string_literal: true

class PostQuery
  extend Memoist

  class Error < StandardError; end
  class TagLimitError < Error; end

  # Metatags that don't count against the user's tag limit.
  UNLIMITED_METATAGS = %w[
    status rating limit is id date age filesize filetype parent child md5 width
    height duration mpixels ratio score upvote downvotes favcount embedded
    tagcount pixiv_id pixiv holds
  ]

  # Metatags that define the order of search results. These metatags can't be used more than once per query.
  ORDER_METATAGS = %w[order ordfav ordvote ordfavgroup ordpool]

  # Metatags that can't be used more than once per query, and that can't be used with OR or NOT operators.
  SINGLETON_METATAGS = ORDER_METATAGS + %w[limit random]

  attr_reader :current_user, :default_order
  private attr_reader :tag_limit, :safe_mode, :builder

  delegate :tag?, :metatag?, :wildcard?, :metatags, :wildcards, :tag_names, :to_infix, :to_pretty_string, to: :ast
  alias_method :safe_mode?, :safe_mode
  alias_method :to_s, :to_infix

  # @param search [String] The search string.
  # @param apply_aliases [Boolean] Whether aliased tags should be resolved.
  # @return [PostQuery] A new PostQuery for the search.
  def self.normalize(search, apply_aliases: true, **options)
    search = search.to_s.strip

    # Optimize zero tag and single tag searches
    if search.blank?
      PostQuery.new(AST.all, **options)
    elsif search.match?(%r{\A[a-zA-Z0-9][a-zA-Z0-9();/+!?&'._~-]*\z}) && !search.downcase.in?(["and", "or"])
      post_query = PostQuery.new(AST.tag(search), **options)
      apply_aliases ? post_query.replace_aliases : post_query
    else
      post_query = PostQuery.new(search, **options)
      post_query = post_query.replace_aliases if apply_aliases
      post_query.rewrite_opts.trim
    end
  end

  # Perform a search and return the resulting posts
  def self.search(search, ...)
    post_query = PostQuery.normalize(search, ...)
    post_query.validate_tag_limit!
    post_query.with_implicit_metatags.posts
  end

  # @param estimated [AST, nil] for a query #with_implicit_metatags made: the
  #   search as typed, without the terms the viewer's situation adds (safe
  #   mode's included), which #estimated_count reads (see there).
  # The order a person browsing the site reads as "newest first": the
  # original date (ORIGINAL_DATES.md D4). The HTML listing, its gallery
  # window and the post view's neighbours default to it; the API does not.
  LISTING_DEFAULT_ORDER = "posted_desc"

  # @param default_order [String, nil] the order a search that names none is
  #   listed by (PostQueryBuilder#effective_order); nil is id_desc. The HTML
  #   listing passes "posted_desc" (the original date, ORIGINAL_DATES.md);
  #   the API keeps id_desc, because its clients page by id cursors from the
  #   first page on. Carried to every copy this query makes, so the listing,
  #   the gallery window and the neighbours read one order.
  def initialize(search_or_ast, current_user: User.anonymous, tag_limit: nil, safe_mode: false, implicit: false, estimated: nil, default_order: nil)
    if search_or_ast.is_a?(AST)
      @ast = search_or_ast
    else
      @search = search_or_ast.to_s
    end

    @current_user = current_user
    @tag_limit = tag_limit
    @safe_mode = safe_mode
    @implicit = implicit
    @estimated = estimated
    @default_order = default_order
  end

  # Build a new PostQuery from the given AST and the current settings.
  def build(ast)
    query = PostQuery.new(ast, current_user: current_user, tag_limit: tag_limit, safe_mode: safe_mode, implicit: @implicit, default_order: default_order)
    @drop_taken_down ? query.drop_taken_down! : query
  end

  # This query with its taken-down posts left out for a viewer below
  # Moderator. A taken-down post has no metatag, so it cannot be negated in
  # the AST as status:banned and status:deleted are; it is a row filter on
  # the bit flag instead (PostQueryBuilder#posts). Only the gallery window
  # asks (PostSets::Post#window_query); #build carries it to the copies it
  # makes.
  def without_taken_down
    PostQuery.new(ast, current_user: current_user, tag_limit: tag_limit, safe_mode: safe_mode, implicit: @implicit, estimated: @estimated, default_order: default_order).drop_taken_down!
  end

  # Whether the rows leave out taken-down posts: asked for
  # (#without_taken_down), and the viewer is one Post#banblocked? hides them
  # from.
  def taken_down_dropped?
    @drop_taken_down.present? && !current_user.is_moderator?
  end

  protected

  # Set on a fresh copy only, before anything is memoized (#without_taken_down, #build).
  def drop_taken_down!
    @drop_taken_down = true
    self
  end

  public

  def builder
    @builder ||= PostQueryBuilder.new(self, current_user, tag_limit: tag_limit, safe_mode: safe_mode)
  end

  def search
    @search ||= ast.to_infix
  end

  def ast
    @ast ||= Parser.parse(search, metatags: PostQueryBuilder::METATAGS)
  end

  # matrix_rooms: false leaves out gate 3's row filter (#matrix_rooms_condition)
  # -- for the counts alone, which stay as they are (operator, 2026-10-15).
  def posts(matrix_rooms: true)
    validate_metatags!
    builder.posts(to_nnf, matrix_rooms: matrix_rooms)
  end

  def paginated_posts(...)
    validate_metatags!
    builder.paginated_posts(to_nnf, ...)
  end

  # The order this search is listed by (PostQueryBuilder#effective_order).
  def effective_order
    builder.effective_order(self)
  end

  # Perform a search and return N posts, or none if the search times out.
  #
  # @param n [Integer] The number of posts to return.
  # @param timeout [Integer] The search timeout, in milliseconds.
  # @param count [Integer] The number of posts matched by the search. An optional optimization if the search count is known ahead of time.
  # @return [Array<Post>]
  #
  # Paged for this query's own user (the browsing tier asks the viewer, not
  # CurrentUser).
  def posts_with_timeout(n, timeout: current_user.statement_timeout, count: post_count, **options)
    Post.with_timeout(timeout, []) do
      paginated_posts(1, limit: n, count: count, viewer: current_user, **options).to_a
    end
  end

  # The name of the only tag in the query, if the query contains a single tag. The tag may not exist. The query may contain other metatags or wildcards, and the tag may be negated.
  def tag_name
    tag_names.first if has_single_tag?
  end

  # The only tag in the query, if the query contains a single tag. The query may contain other metatags or wildcards, and the tag may be negated.
  def tag
    tags.to_a.first if has_single_tag?
  end

  # The list of all tags contained in the query.
  def tags
    Tag.where(name: tag_names)
  end

  # The only pool in the query, if the query contains a single pool.
  def pool
    Pool.find_by_name(find_metatag(:pool)) if is_single_pool?
  end

  # True if this search would return all posts (normally because the search is the empty string).
  def is_empty_search?
    ast.all?
  end

  # True if this search would return nothing (normally because there was a syntax error).
  def is_null_search?
    ast.none?
  end

  # True if the search is a single, non-negated metatag search for the given metatag. Assumes the query has been normalized.
  def is_metatag?(name, value = nil)
    if value.nil?
      metatag? && has_metatag?(name)
    else
      metatag? && find_metatag(name) == value.to_s
    end
  end

  # True if the search consists of a single tag, metatag, or wildcard.
  def is_single_term?
    tag_names.size + metatags.size + wildcards.size == 1
  end

  # True if this search consists only of a single non-negated tag, with no other metatags or operators.
  def is_simple_tag?
    ast.tag?
  end

  # True if the search contains a single tag. It may have other metatags or wildcards, and the tag may be negated.
  def has_single_tag?
    tag_names.one?
  end

  def is_single_pool?
    is_metatag?(:pool)
  end

  # True if the search depends on the current user because of permissions or privacy settings.
  def is_user_dependent_search?
    metatags.any? do |metatag|
      # XXX date: is user dependent because it depends on the current user's time zone
      # parent: and child: are answered over the relatives the viewer may be
      # told of (Post.unnamed_parent_sql, Post.named_child_sql), so their
      # count is the viewer's own: keyed as one, one viewer's child:any count
      # was served to the next (boo.122 D2). is:parent, is:child, has:parent
      # and has:children are the same queries under another name.
      metatag.name.in?(%w[date upvoter upvote downvoter downvote commenter comm comment search flagger fav ordfav ordvote favgroup ordfavgroup parent child]) ||
      metatag.name.in?(%w[is has]) && metatag.value.downcase.in?(%w[parent child children]) ||
      metatag.name == "status" && metatag.value == "unmoderated" ||
      metatag.name == "disapproved" && !metatag.value.downcase.in?(PostDisapproval::REASONS)
    end
  end

  def select_metatags(*names)
    metatags.select { |metatag| metatag.name.in?(names.map(&:to_s).map(&:downcase)) }
  end

  def has_metatag?(*names)
    select_metatags(*names).present?
  end

  def find_metatag(*names)
    select_metatags(*names).first&.value
  end

  # Return a new PostQuery with unnecessary AND and OR clauses eliminated.
  def trim
    build(ast.trim)
  end

  # Return a new PostQuery with the '~' operator replaced with OR clauses.
  def rewrite_opts
    build(ast.rewrite_opts)
  end

  # Return a new PostQuery with aliases replaced.
  def replace_aliases
    return self if aliases.empty?
    build(ast.replace_tags(aliases))
  end

  # Return a new PostQuery with implicit metatags added.
  #
  # NOT -status:deleted, whatever this comment said before -- but not because
  # upstream stopped hiding deleted posts. It INVERTED the preference:
  # hide_deleted_posts (opt out, default show) was retired to
  # _unused_hide_deleted_posts, and show_deleted_posts (opt in, default hide)
  # took its place. Deleted posts are hidden by default; the surviving setting
  # is the one that reveals them.
  #
  # The hiding just does not happen here. It happens at the RENDER layer:
  # PostPreviewComponent#render? declines to draw a deleted post unless
  # show_deleted. So the query returns deleted posts and counts them, and the
  # page simply does not draw them -- which is why a page can report more
  # results than it shows.
  #
  # What IS added here: #implicit_metatags -- rating restrictions under safe
  # mode, deleted posts, the posts hidden by id, and the gated tags for a
  # viewer let in to some of them.
  #
  # And the viewer's own query is marked as such (implicit), which is what
  # brings both row filters with it: gate 3's (#matrix_rooms_condition) and
  # the hidden tags' (#hidden_tags_condition).
  def with_implicit_metatags
    query = implicit_metatags.empty? ? ast : AST.new(:and, [ast, *implicit_metatags])
    PostQuery.new(query, current_user: current_user, tag_limit: tag_limit, safe_mode: safe_mode, implicit: true, estimated: counted_ast, default_order: default_order)
  end

  # Orders that only re-sort the rows (Post.order_matches). An order that can
  # drop rows is not here: artcomm inner-joins the commentaries, and the count
  # columns join their stats.
  REORDER_ONLY_ORDERS = %w[
    id id_asc id_desc md5 md5_asc md5_desc score score_asc score_desc
    favcount favcount_asc created_at created_at_asc created_at_desc
    posted posted_asc posted_desc
    change change_asc change_desc mpixels mpixels_asc mpixels_desc
    filesize filesize_asc filesize_desc tagcount tagcount_asc tagcount_desc
    comment comment_asc comm comm_asc comment_bumped comment_bumped_asc
    note note_asc portrait landscape random
  ].freeze

  # The search with its re-sort-only order: terms taken out, for the count:
  # the gallery appends the viewer's remembered sort to every search
  # (PostsController#apply_modulation_panel_memory), and "landscape
  # order:id_desc" is no longer one tag, so no estimate applied and every
  # such count was an exact count over the whole table. order: is only ever
  # a top-level term (#validate_metatags! refuses it negated or OR-ed).
  def counted_ast
    reorder_only = ->(node) { node.metatag? && node.name == "order" && node.value.to_s.downcase.in?(REORDER_ONLY_ORDERS) }
    return AST.all if reorder_only.call(ast)
    return ast unless ast.and?

    kept = ast.children.reject(&reorder_only)
    kept.empty? ? AST.all : AST.new(:and, kept).trim
  end

  # GATE 3 FOR POSTS (fourier-basis docs/design/GATE3_MATRIX_POSTS.md;
  # Post#hidden_by_matrix_rooms?): a Matrix post is in the viewer's results
  # only when its rooms meet theirs. ONE row filter, `posts.room_ids &&
  # '{<viewer's set>}'::integer[]`, with the set INLINED as a literal -- not a
  # bound parameter, not a subquery -- beside the tag condition, so it
  # composes with any search in one query; and no index on room_ids, so the
  # planner keeps the tag or id plan and checks the overlap on the rows it
  # visits (measured 2026-10-15 at 1M Matrix posts in 10k rooms: <= 3 ms for
  # newest, common and rare tags, neighbours and post pages; <= 0.35 s for a
  # mid tag; with an index, 113 s). A post that is not a Matrix post carries
  # {0} and every set holds 0.
  #
  # NOT a metatag: the count cache is keyed by the query string, and counts
  # stay as they are (operator, 2026-10-15: "don't break the site
  # functionally over the potential of a tag count mismatch") -- so
  # CountMethods count without it, and one viewer's rooms never key a count.
  # Only the viewer's own query (#with_implicit_metatags) carries it.
  #
  # Signed out, the posts placed on a public creator's page a signed-out
  # viewer opened are ORed in, fresh, with rooms left (operator, 2026-11-01;
  # MatrixViewerRooms.condition): the one exception to the overlap.
  def matrix_rooms_condition
    return nil unless @implicit && MatrixViewerRooms.enforced_for?(current_user)

    MatrixViewerRooms.condition(current_user)
  end

  # THE HIDDEN TAGS AS ONE ROW FILTER, on every query the viewer's own search
  # builds (#with_implicit_metatags), counts included: no tag of the row is
  # among every name that hides a post from this viewer -- the creator
  # prefixes hidden from them, the banished tags, and the gated tags when
  # nothing gated is let through to them. Decided on the rows the search
  # visits, never beforehand: until 2026-10-24 the creator-prefix posts were
  # plucked first, every request, and sent as an id list.
  #
  # Why (measured on production as a Member, 2026-10-17): the post view's
  # payload ran 5-8 searches, and in each the id list -- 60,758 ids, plucked
  # in 290-380 ms of SQL per request -- was compiled again (85-133 ms of Ruby)
  # and sent as a 460 KB literal (1.38 MB in a random roll), and every gated
  # or banished tag was its own negated term, so tag_string was split 26
  # times per row: one && term ran the same statement in 30-37 ms against
  # 289-306. The galleries and counts paid the same pluck (220 ms warm, 2.6 s
  # cold on the dev DB's 1.21M posts, 2026-10-24) and the literal: production's
  # signed-out /posts.json?limit=1 took 0.70-1.21 s warm, mostly those two.
  # With the filter instead (dev, anonymous, 2026-10-24): a gallery page
  # 19.9 -> 0.62 ms, order:score 57.8 -> 1.1 ms, an exact count 6.6 -> 1.2 s
  # and 2.6 -> 0.44 s. An exact count over many matches still runs the
  # filter on each, about 36 us a row: a Member's "1girl solo" (678,262
  # matches) took 24.7 s on the dev DB, far past the 1 s count timeout --
  # and was cancelled at 60 s with the id list. A viewer's own gated allow
  # stays ids (#gated_metatags), as do the untagged jailed posts
  # (#hidden_post_metatags).
  #
  # Not slower anywhere measured. ai-generated order:id, side by side warm on
  # the dev DB as a Member (2026-10-24): 3.71 s with the filter, 3.80-3.85 s
  # with the id list. Both walk posts_pkey past 370,582 rows to find 20,
  # because the planner expects 13,557 visible ai-generated posts and there
  # are 57; a bitmap scan on the tag and a top-N sort takes 0.44 s. That is
  # a planner misestimate the two shapes share, not this filter's cost.
  #
  # Like #matrix_rooms_condition, not a metatag, so not in the query string
  # the count cache is keyed by: #count_cache_key carries its digest.
  #
  # ITS SHAPE IS ITS COST: each of the row's tags probed against the names by
  # hash (= ANY over an array of nine or more is hashed), not NOT (tags &&
  # names), which compares every tag with every name. Measured with 235
  # names on a 2.1M-row synthetic posts table (dev postgres, 2026-10-18;
  # 75,738 rows hidden, near production's 60,758): && cost 87 us a row
  # (17.4 s over 200,000 rows), this 6 us (1.2 s), the old id list 0.19 us
  # (38 ms) once its literal was parsed (3 ms a statement). && was also priced
  # by the planner as nearly free, so it would pick a plan that runs it on
  # every row a tag matches; this one is priced at its cost, and the
  # neighbours' keyset reads (an id-index walk to 7 rows) ran in 0.1-2.4 ms
  # with it against 3.4-5.7 ms with the id list. On the dev DB's real posts
  # (2026-10-24) it cost 20-36 us a visited row, not the synthetic table's 6:
  # real rows carry more tags to split. Not measured: production's own plans.
  #
  # Since 2026-11-28 it is the viewer's WHOLE hidden set, not only names:
  # the flagged quarantine is names here too (#row_filter_names; a posting
  # bot's own uploads excepted in the same filter), and the posts their
  # creator hides are a subquery the database runs
  # (#creator_hidden_condition). Before, both were ids PostQuery plucked and
  # sent back as one negated id term -- 23,824 of them for a signed-out
  # visitor, most of the newest page's 5.6 ms on production; this shape ran
  # the same page in 0.5-1.0 ms on an index scan (read-only EXPLAIN,
  # production, 2026-11-28). No list of the site's size passes through Ruby,
  # and no parser or length cap sits on the way. It is never rescued: a set
  # that cannot be read fails the search, and a failed search shows nothing.
  def hidden_tags_condition
    return @hidden_tags_condition if defined?(@hidden_tags_condition)
    return @hidden_tags_condition = nil unless @implicit

    terms = [hidden_names_condition, creator_hidden_condition].compact
    @hidden_tags_condition = terms.empty? ? nil : terms.join(" AND ")
  end

  # The tag-name half of #hidden_tags_condition: one split of tag_string,
  # each tag probed against the names by hash. A posting bot that sees the
  # flagged posts it uploaded (TagQuarantine.flagged_posts_visible_to :own)
  # has the flagged names in the same probe, for other uploaders' posts.
  def hidden_names_condition
    names = row_filter_names
    others = flagged_names_on_others_posts
    return nil if names.empty? && others.empty?

    probes = []
    probes << Post.sanitize_sql_array(["hidden.name = ANY(?::text[])", CreatorVisibility.text_array(names)]) if names.any?
    probes << Post.sanitize_sql_array(["(posts.uploader_id <> ? AND hidden.name = ANY(?::text[]))", Integer(current_user.id), CreatorVisibility.text_array(others)]) if others.any?
    "NOT EXISTS (SELECT 1 FROM unnest(string_to_array(posts.tag_string, ' ')) AS hidden(name) WHERE #{probes.join(" OR ")})"
  end

  # The flagged names whose posts this viewer sees only where they uploaded
  # them: a posting bot's (TagQuarantine, operator rulings 2026-10-12).
  def flagged_names_on_others_posts
    flagged = TagQuarantine.flagged_names
    return [] if flagged.empty? || TagQuarantine.flagged_posts_visible_to(current_user) != :own

    flagged.to_a.sort
  end

  # The posts hidden from this viewer by their creator's panel
  # (CreatorVisibility; design CREATOR_VISIBILITY section 6, ruled
  # 2026-10-07: excluded at QUERY level, from results, the count, the
  # paginator and the neighbours, as gate 1 is). The rule's statement as a
  # subquery the database hashes once, and the posts decided one by one
  # (they grow with this viewer's own relations) as an integer array.
  # posts.id is NOT NULL and the subquery's NULLs are dropped, so NOT IN is
  # exact. nil when nothing is hidden by a creator.
  def creator_hidden_condition
    parts = CreatorVisibility.hidden_parts(current_user)
    return nil if parts.nil?

    terms = []
    terms << "posts.id NOT IN (SELECT creator_hidden.post_id FROM (#{parts[:sql]}) AS creator_hidden WHERE creator_hidden.post_id IS NOT NULL)" if parts[:sql]
    terms << "posts.id <> ALL('{#{parts[:decided].map { Integer(it) }.join(",")}}'::integer[])" if parts[:decided].any?
    terms.empty? ? nil : terms.join(" AND ")
  end

  # Return a new PostQuery with terms sorted into alphabetical order.
  def sort
    build(ast.sort)
  end

  # Return a new PostQuery converted to negation normal form.
  def to_nnf
    build(ast.to_nnf)
  end

  # Return a hash mapping aliased tag names to real tag names.
  # Fork: an alias or abbreviation whose target is a quarantined name hidden
  # from this viewer (TagQuarantine.hidden_names_for) is not applied: the
  # resolved search is echoed back -- the page title, the canonical link,
  # the History link, the random redirect -- and would name the hidden tag
  # to someone who typed only the alias. Unresolved, the typed name matches
  # what a name never used matches, and the hidden posts are excluded anyway.
  def aliases
    found = TagAlias.aliases_for(tag_names)
    return found if found.empty?

    hidden = TagQuarantine.hidden_names_for(current_user)
    hidden.empty? ? found : found.reject { |_antecedent, consequent| hidden.include?(consequent) }
  end

  # Implicit metatags are added by the viewer's situation rather than typed by
  # them: rating:g,s under safe mode, deleted posts, the untagged jailed posts,
  # and the gated tags for a viewer without sees_restricted_posts let in to some of them. The
  # creator-prefix names, the banished and flagged tags, the gated tags for a
  # viewer let in to none, and the creator-hidden posts are
  # #hidden_tags_condition's.
  def implicit_metatags
    safe_mode_metatags + gated_metatags + deleted_metatags + hidden_post_metatags
  end

  # The names #hidden_tags_condition excludes whoever uploaded the post;
  # see there. The flagged names for every viewer who may see none of their
  # posts -- the same rule Post.hidden_from applies at the doors.
  def row_filter_names
    names = CreatorPrefixes.hidden_tag_names_for(current_user)
    flagged = TagQuarantine.flagged_names
    names += flagged.to_a if flagged.any? && TagQuarantine.flagged_posts_visible_to(current_user) == :none
    names += TagBanishment.post_tags.to_a if TagBanishment.withholds_posts_from?(current_user)
    names += Danbooru.config.restricted_tags if gated_by_name?
    names.uniq.sort
  end

  # Gate 1 applies to this viewer and lets none of its posts through to them,
  # so it is the restricted tags alone -- a name filter.
  def gated_by_name?
    Danbooru.config.restricted_tags.present? && !current_user&.sees_restricted_posts? && Post.gated_allowed_ids(current_user).empty?
  end

  # Posts hidden from this viewer BY ID: only those jailed without the tag
  # (Post.untagged_jailed_ids), and only for whoever sees deleted posts and
  # is not the pipeline -- for everyone else they are deleted, and
  # deleted_metatags leaves them out. A short, cached list. The flagged
  # quarantine and the creator-hidden posts were ids here until 2026-11-28;
  # they are #hidden_tags_condition's now, computed by the database.
  def hidden_post_metatags
    return [] unless current_user&.can_see_deleted_posts? && TagBanishment.withholds_posts_from?(current_user)

    id_metatags(Post.untagged_jailed_ids.to_a.sort).map(&:-@)
  end

  # The ids of a term this class adds for the viewer's situation, as opposed
  # to an id: list the searcher typed. Post's id metatag takes it without
  # RangeParser, as ONE term of any length
  # (Searchable#integer_list_matches); a typed list is parsed and capped at
  # RangeParser::MAX_ITEMS.
  #
  # Both other shapes have failed on production. One string term over the
  # cap was refused, and Searchable#attribute_matches answers a refusal with
  # `none` -- which, negated as the hidden term is, is every post: from the
  # upstream cap (2026-11-11) until 2026-11-28 the whole flagged quarantine
  # was listed to every viewer below admin. Terms of at most MAX_ITEMS each
  # (9c9f4c4f2, 2026-11-28) were 24 negated subplans; the planner took each
  # as half the rows, multiplied them to one row, and answered the anonymous
  # newest page with a seq scan and sort of every post -- past the search
  # timeout, so the media door that asks it refused images. The same ids as
  # one term: an index scan, 20 rows in 8 ms (read-only EXPLAIN, production).
  # The flagged and creator-hidden sets left this shape the same day
  # (#hidden_tags_condition): the database computes them.
  class IdList < String
    attr_reader :ids

    def initialize(ids)
      @ids = ids.map { Integer(it) }.freeze
      super(@ids.join(","))
    end
  end

  def id_metatags(ids)
    ids.empty? ? [] : [AST.metatag("id", IdList.new(ids))]
  end

  def safe_mode_metatags
    return [] unless safe_mode?

    tags = Danbooru.config.safe_mode_restricted_tags.map { |tag| -AST.tag(tag) }
    # rating:g,s -- the metatag reads one letter per comma-separated value
    # (Post.rating_matches), so the set is spelled out, not named "sfw".
    [AST.metatag("rating", Post::RATING_ALIASES[:sfw].join(",")), *tags]
  end

  # A deleted post is not in anyone's results unless they are allowed to see
  # deleted posts at all.
  #
  # Here rather than only in PostSets, because the operator's rule is that a
  # surface must not change the answer: the gallery, the API, a pool's contents
  # and a related-posts strip all run through this, and a filter applied only at
  # the place that draws thumbnails would leave the other three answering
  # honestly about something that is supposed to be gone.
  #
  # It also fixes the count, which the render-layer approach cannot: a page that
  # says "12 results" and draws 11 has told you the twelfth exists.
  #
  # Note the uploader is NOT excepted here. They reach their own deleted posts
  # by direct link, which is what an appeal needs; carving them out of the
  # search filter would mean building a per-viewer OR into every query to buy
  # something nobody asked for.
  def deleted_metatags
    return [] if current_user.blank? || current_user.can_see_deleted_posts?

    [-AST.metatag("status", "deleted")]
  end

  # Gate 1 (Post#hidden_as_gated?): gated posts are removed from the searches
  # of every viewer without sees_restricted_posts (User#sees_restricted_posts?), whatever their
  # level, rather than listed with the image withheld.
  #
  # Here rather than in a filter over the results, because it has to hold for
  # things a filter never sees: the post COUNT, the paginator, "N posts", and
  # the neighbour lookups that drive post-to-post navigation. A row that is
  # excluded from the query cannot leak through any of them.
  #
  # For a viewer nobody let in, the gated tags are names in
  # #hidden_tags_condition, as a signed-out visitor's are, so the two share
  # a count cache entry by its digest. A viewer with gated posts of their own
  # or a creator's allow (Post.gated_allowed_ids) gets (-loli -shota ...) OR
  # id:<theirs>: "none of these tags, or one of my ids" -- row filters on
  # the rows the search visits, never a NOT IN over every gated post. The id
  # list is in the query, so in their count cache key; split by
  # #id_metatags, or a long one would answer none and leave out their own.
  def gated_metatags
    return [] if Danbooru.config.restricted_tags.blank? || current_user&.sees_restricted_posts?
    return [] if gated_by_name?

    excluded = Danbooru.config.restricted_tags.map { |tag| -AST.tag(tag) }
    allowed = Post.gated_allowed_ids(current_user)
    allowed.empty? ? excluded : [AST.new(:or, [AST.new(:and, excluded), *id_metatags(allowed.sort)])]
  end

  concerning :CountMethods do
    extend Memoist

    # @return [Integer, nil] The number of posts returned by the search, or nil on timeout.
    def post_count
      @post_count ||= fast_count
    end

    # Return an estimate of the number of posts returned by the search. By default, we try to use an
    # estimated or cached count before doing an exact count.
    #
    # @param timeout [Integer] The database timeout in milliseconds
    # @param estimate_count [Boolean] If true, estimate the count with inexact methods.
    # @param skip_cache [Boolean] If true, don't use the cached count.
    # @return [Integer, nil] The number of posts, or nil on timeout.
    def fast_count(timeout: 1_000, estimate_count: true, skip_cache: false)
      count = nil
      count = estimated_count(timeout) if estimate_count
      count = cached_count(timeout) if count.nil? && !skip_cache
      count = exact_count(timeout) if count.nil? && skip_cache
      count
    end

    # @param timeout [Integer] The maximum amount of time to spend calculating the count.
    # @param exact_count_threshold [Integer] If the estimate is below this threshold, return an exact count instead.
    # @return [Integer, nil] The estimated post count, or nil if we can't compute a good estimate.
    #
    # Fork: the estimates read the search AS TYPED (@estimated), not with the
    # terms the viewer's situation adds (#implicit_metatags, safe mode's
    # rating filter included: it made every safe-mode search non-estimable).
    # Counts are not a visibility surface (operator, 2026-10-17: "The tag
    # count doesn't need to be the same and it also doesn't need to be
    # different. It's a non issue altogether."), and with those terms no
    # search was ever one tag or blank, so every count of a popular search
    # was an exact count over the whole posts table: past the 1 s count
    # timeout, the page lost its count (production 2026-10-15..17: 263 of
    # 273 statement timeouts). A search the estimates do not cover -- id:,
    # md5:, several tags -- falls through to the exact count, with the
    # viewer's terms and #hidden_tags_condition as every search has them,
    # cached under their digest (#count_cache_key); and a tag name hidden
    # from the viewer counts 0, as a name never used does.
    def estimated_count(timeout = 1_000, exact_count_threshold: 20_000)
      return estimated_query.estimated_count(timeout, exact_count_threshold: exact_count_threshold) if estimated_query

      if is_simple_tag? && tag_name.in?(Tag.hidden_names_for(current_user, by_creator: false))
        # A gated name, for a viewer without sees_restricted_posts let in to some of its posts
        # (their own uploads, a creator's allow; #gated_metatags): counted
        # exactly over what they may see, never 0 beside rows they can see.
        (tag_name.in?(Danbooru.config.restricted_tags) && Post.gated_allowed_ids(current_user).any?) ? nil : 0
      elsif is_simple_tag? && CreatorVisibility.hidden_tag_names_among(current_user, [tag_name]).any?
        0
      elsif is_empty_search? || is_metatag?(:rating)
        # If there's a small number of posts, then the estimate may be noticeably off if the table hasn't been vacuumed
        # recently. Return the exact number of posts because calculating it is fast enough anyway.
        if estimated_row_count < exact_count_threshold
          exact_count(timeout)
        else
          estimated_row_count
        end
      elsif is_simple_tag?
        tag.try(:post_count)
      elsif (is_metatag?(:status) || is_metatag?(:is)) && metatags.sole.value.in?(%w[pending flagged appealed modqueue unmoderated])
        exact_count(timeout)
      elsif is_metatag?(:pool) || is_metatag?(:ordpool)
        name = find_metatag(:pool, :ordpool)

        if name.downcase.in?(Pool::RESERVED_NAMES)
          nil
        else
          Pool.find_by_name(name)&.post_count || 0
        end
      elsif is_metatag?(:fav) || is_metatag?(:ordfav)
        name = find_metatag(:fav, :ordfav)
        user = User.find_by_name(name)

        if user.nil?
          0
        elsif Pundit.policy!(current_user, user).can_see_favorites?
          user.favorite_count
        else
          nil
        end
      end
    end

    # The search as typed, for #estimated_count; nil on a query that is
    # already that.
    memoize def estimated_query
      PostQuery.new(@estimated, current_user: current_user, tag_limit: tag_limit, safe_mode: safe_mode) if @estimated
    end

    # Estimate the count by parsing the Postgres EXPLAIN output.
    memoize def estimated_row_count
      ExplainParser.new(posts(matrix_rooms: false)).row_count
    end

    def cached_count(timeout, duration: 5.minutes)
      Cache.get(count_cache_key, duration) do
        exact_count(timeout)
      end
    end

    def exact_count(timeout)
      Post.with_timeout(timeout) do
        posts(matrix_rooms: false).count
      end
    end

    # The hidden-tag filter is not in the query string (#hidden_tags_condition),
    # so its digest leads the key: a viewer is never served the count of one
    # whose hidden set differs, and viewers whose sets match share an entry.
    # It carries the names, so a newly hidden prefix or a new hidden tag is a
    # new key; what can sit in a cached count for its 5 minutes is only a post
    # that newly gained a name already hidden, or one a creator newly hid in
    # a gallery already hiding (the creator subquery's text names galleries,
    # not posts). A count, never the post: the rows are filtered live. First,
    # so no search's text can end in what looks like another viewer's digest.
    def count_cache_key
      hidden = Cache.hash("#{hidden_tags_condition}#{" -taken_down" if taken_down_dropped?}")
      if is_user_dependent_search?
        "post-count-for-user:#{current_user.id.to_i}:#{hidden}:#{self}"
      else
        "post-count:#{hidden}:#{self}"
      end
    end
  end

  concerning :ValidationMethods do
    def validate_tag_limit!
      return if is_empty_search? || is_simple_tag?
      raise TagLimitError if tag_limit.present? && term_count > tag_limit
    end

    def validate_metatags!
      return if is_empty_search? || is_simple_tag?
      return if metatags.empty?

      order_metatags = select_metatags(*ORDER_METATAGS).map(&:to_s).map(&:downcase).uniq
      raise Error, "#{order_metatags.to_sentence} can't be used together." if order_metatags.size > 1

      SINGLETON_METATAGS.each do |name|
        metatag = select_metatags(name).first
        raise Error, "'#{name}:' can't be used more than once." if select_metatags(name).map(&:to_s).map(&:downcase).uniq.size > 1
        raise Error, "'#{metatag}' can't be negated." if metatag&.parents&.any?(&:not?)
        raise Error, "'#{metatag}' can't be used with the 'or' operator." if metatag&.parents&.any?(&:or?)
      end
    end

    # The number of unique tags, wildcards, and metatags in the search, excluding metatags that don't count against the user's tag limit.
    def term_count
      tag_names.size + wildcards.size + metatags.count { !it.name.in?(UNLIMITED_METATAGS) }
    end

    # @return [Integer] The total number of terms in the query, including free metatags.
    def total_term_count
      tag_names.size + wildcards.size + metatags.size
    end
  end

  memoize :tags, :replace_aliases, :with_implicit_metatags, :to_nnf, :aliases, :implicit_metatags, :safe_mode_metatags, :gated_metatags, :deleted_metatags, :hidden_post_metatags, :term_count, :matrix_rooms_condition
end
