# frozen_string_literal: true

# A PostQueryBuilder represents a post search. It contains all logic for parsing
# and executing searches.
#
# @example
#   PostQueryBuilder.new(PostQuery.new("touhou rating:s")).build
#   #=> <set of posts>
#
class PostQueryBuilder
  RANDOM_SORT_CEILING = 10_000

  extend Memoist

  # How many tags a `blah*` search should match.
  MAX_WILDCARD_TAGS = 100

  COUNT_METATAGS = %w[
    comment_count deleted_comment_count active_comment_count
    note_count deleted_note_count active_note_count
    flag_count
    child_count deleted_child_count active_child_count
    pool_count deleted_pool_count active_pool_count series_pool_count collection_pool_count
    appeal_count approval_count replacement_count disapproval_count
  ]

  # allow e.g. `deleted_comments` as a synonym for `deleted_comment_count`
  COUNT_METATAG_SYNONYMS = COUNT_METATAGS.map { |str| str.delete_suffix("_count").pluralize }

  # gentags, arttags, copytags, chartags, metatags
  CATEGORY_COUNT_METATAGS = TagCategory.short_name_list.map { |category| "#{category}tags" }

  METATAGS = %w[
    user approver commenter comm noter noteupdater artcomm commentaryupdater
    flagger appealer upvote downvote fav ordvote ordfav favgroup ordfavgroup reacted pool
    ordpool note comment commentary id rating source status filetype
    disapproved parent child search embedded md5 pixelhash width height mpixels ratio
    score upvotes downvotes favcount filesize date age posted order limit tagcount pixiv_id pixiv
    unaliased exif duration random is has ai holds
  ] + COUNT_METATAGS + COUNT_METATAG_SYNONYMS + CATEGORY_COUNT_METATAGS

  ORDER_METATAGS = %w[
    id id_desc
    md5 md5_asc
    score score_asc
    upvotes upvotes_asc
    downvotes downvotes_asc
    favcount favcount_asc
    created_at created_at_asc
    posted posted_asc
    change change_asc
    comment comment_asc
    comment_bumped comment_bumped_asc
    note note_asc
    artcomm artcomm_asc
    mpixels mpixels_asc
    portrait landscape
    filesize filesize_asc
    tagcount tagcount_asc
    duration duration_asc
    disapproved disapproved_asc
    rank
    modqueue
    random
    custom
    none
  ] +
    COUNT_METATAGS +
    COUNT_METATAG_SYNONYMS.flat_map { |str| [str, "#{str}_asc"] } +
    CATEGORY_COUNT_METATAGS.flat_map { |str| [str, "#{str}_asc"] }

  attr_reader :post_query, :current_user, :tag_limit, :safe_mode
  alias_method :safe_mode?, :safe_mode

  # @param post_query [PostQuery] the tag search
  # @param current_user [User] the user performing the search
  # @param tag_limit [Integer] the user's tag limit
  # @param safe_mode [Boolean] whether safe mode is enabled. if true, return no Questionable or Explicit posts.
  def initialize(post_query, current_user = User.anonymous, tag_limit: nil, safe_mode: false)
    @post_query = post_query
    @current_user = current_user
    @tag_limit = tag_limit
    @safe_mode = safe_mode
  end

  def table_for_metatag(metatag)
    if metatag.in?(COUNT_METATAGS)
      metatag[/(?<table>[a-z]+)_count\z/i, :table]
    else
      nil
    end
  end

  def tables_for_query(post_query)
    metatag_names = post_query.metatags.map(&:name)
    metatag_names << post_query.find_metatag(:order).remove(/_(asc|desc)\z/i) if post_query.has_metatag?(:order)

    tables = metatag_names.map { |metatag| table_for_metatag(metatag.to_s) }
    tables.compact.uniq
  end

  def add_joins(post_query, relation)
    tables = tables_for_query(post_query)
    relation = relation.with_stats(tables)
    relation
  end

  # Generate a SQL relation from a PostQuery.
  def build_relation(post_query, relation = Post.all)
    post_query.ast.visit do |node, *children|
      case node.type
      in :all
        relation.all
      in :none
        relation.none
      in :tag
        relation.tags_include(node.name)
      in :metatag
        relation.metatag_matches(node.name, node.value, current_user, quoted: node.quoted?)
      in :wildcard
        tag_names = Tag.wildcard_matches(node.name).limit(MAX_WILDCARD_TAGS).pluck(:name)
        relation.where_array_includes_any("string_to_array(posts.tag_string, ' ')", tag_names)
      in :not
        children.first.negate_relation
      in :and
        joins = children.flat_map(&:joins_values)
        orders = children.flat_map(&:order_values)
        nodes = children.map { |child| child.except(:joins).joins(joins).order(orders) }
        nodes.reduce(&:and)
      in :or
        joins = children.flat_map(&:joins_values)
        orders = children.flat_map(&:order_values)
        nodes = children.map { |child| child.except(:joins).joins(joins).order(orders) }
        nodes.reduce(&:or)
      end
    end
  end

  def posts(post_query, relation = Post.unscoped, includes: nil, matrix_rooms: true)
    relation = add_joins(post_query, relation)
    relation = build_relation(post_query, relation)
    # Fork: gate 3 for posts (PostQuery#matrix_rooms_condition).
    relation = relation.where(post_query.matrix_rooms_condition) if matrix_rooms && post_query.matrix_rooms_condition
    # Fork: the hidden tags as one row filter, on every implicit query
    # (PostQuery#hidden_tags_condition).
    relation = relation.where(post_query.hidden_tags_condition) if post_query.hidden_tags_condition
    # Fork: the gallery window's taken-down rows (PostQuery#without_taken_down).
    relation = relation.merge(Post.bit_flags_match(:is_taken_down, false)) if post_query.taken_down_dropped?

    case (order = effective_order(post_query))
    when :custom
      # Fork: the id term the searcher typed, not one their situation added
      # (PostQuery#hidden_post_metatags' -id:, #gated_metatags' "or id:"),
      # which sit under a NOT or an OR -- or a viewer with anything hidden or
      # allowed would get no results at all.
      ids = post_query.select_metatags(:id).reject { |metatag| metatag.parents.any? { |node| node.not? || node.or? } }.map(&:value)

      if ids.size == 1
        relation = relation.order_custom(ids.first)
      else
        relation = relation.none
      end
    when :ord_metatag
      # no-op
    when :random, :none
      # random:N re-sorts by random() below, after whatever the typed order
      # joined or filtered (order:rank's window), as it always has.
      relation = relation.order_matches(post_query.find_metatag(:order))
    else
      relation = relation.order_matches(order)
    end

    if count = post_query.find_metatag(:random)
      count = Integer(count).clamp(0, User::MAX_PER_PAGE)
      relation = relation.random(count)
    end

    relation = relation.includes(includes) if includes.present?
    relation
  end

  # THE ORDER A SEARCH IS LISTED BY, decided once for the listing (#posts)
  # and the Modulation gallery window (PostSets::Post#window_kind), which
  # pages through the same list by a cursor and must walk the order on
  # screen (GALLERY_WINDOW.md section 2). One of:
  #   - an order_matches key, downcased: the date:/age:/posted: swaps below included,
  #     the query's default_order (or "id_desc") for a missing order, and
  #     "id_desc" for an unknown one (order_matches' own fallback), so the
  #     window never keysets a sort the listing ignored;
  #   - :random  -- order:random, or random:N (a sample, whatever it sorts);
  #   - :none    -- order:none, which has no order to page through;
  #   - :custom  -- order:custom, the order of the typed id: list;
  #   - :ord_metatag -- ordfav/ordvote/ordpool/ordfavgroup, sorted by their
  #     own metatag's join.
  def effective_order(post_query)
    order = post_query.find_metatag(:order)&.downcase

    # HACK: if we're using a date: or age: metatag, default to ordering by
    # created_at instead of id so that the query will use the created_at index.
    if post_query.has_metatag?(:random) || order == "random"
      :random
    elsif post_query.has_metatag?(:date, :age) && order.in?(["id", "id_asc"])
      "created_at_asc"
    elsif post_query.has_metatag?(:date, :age) && order.in?(["id_desc", nil])
      "created_at_desc"
    # The same for posted:, on the original-date index.
    elsif post_query.has_metatag?(:posted) && order.in?(["id", "id_asc"])
      "posted_asc"
    elsif post_query.has_metatag?(:posted) && order.in?(["id_desc", nil])
      "posted_desc"
    elsif order == "custom"
      :custom
    elsif post_query.has_metatag?(:ordfav, :ordvote, :ordpool, :ordfavgroup)
      :ord_metatag
    elsif order == "none"
      :none
    # No order named: the listing's default. The HTML listing's is the
    # original date (PostQuery#default_order); the API's stays id_desc.
    elsif order.nil?
      post_query.default_order.presence || "id_desc"
    elsif Post.unscoped.order_matches(order).order_values == ["posts.id DESC"]
      "id_desc"
    else
      order
    end
  end

  def paginated_posts(post_query, page, count:, small_search_threshold: Danbooru.config.small_search_threshold.to_i, includes: :media_asset, **options)
    posts = posts(post_query, includes: includes).paginate(page, count: count, **options)
    # A LARGE SEARCH SORTED order:random IS SAMPLED, not sorted: ORDER BY
    # random() evaluates every matching post, 2.1-2.6s a page for a 300k-post
    # tag on production data (2026-09-26) and tens of seconds with the posts
    # table out of cache, while Post.random -- the random:N metatag, the
    # gallery's Random button -- seeks along the md5 index in 6-71ms. A search
    # within the ceiling keeps the true shuffle, because the md5 seek is biased
    # on a small one (12 of a 24-post tag's posts in 200 draws) and a small
    # sort is cheap (6ms). A search too slow to count is large. The page asked
    # for stays the pager's page; its posts are a fresh sample, which is all
    # page 3 of a random order ever was (test/unit/random_order_pagination_test.rb).
    # Drawn with some to spare and trimmed to the page: two draws can land on
    # one post, and 200 draws over 369k posts gave 199.
    if post_query.find_metatag(:order)&.downcase == "random" && !post_query.has_metatag?(:random) && (count.nil? || count > RANDOM_SORT_CEILING)
      per_page = posts.records_per_page
      posts = posts(post_query, includes: includes).random(per_page + (per_page / 10) + 2).paginate(page, count: count, **options).offset(0)
    end
    posts = optimize_search(posts, count, small_search_threshold)
    posts.load
  end

  # XXX This is an ugly hack to try to deal with slow searches. By default,
  # Postgres wants to do an index scan down the post id index for large
  # order:id searches, and a bitmap scan on the tag index for small searches.
  # The problem is that Postgres can't always tell whether a search is large or
  # small. For large mutually-exclusive tags like 1girl + multiple_girls,
  # Postgres assumes the search is large when actually it's small. For small
  # tags, Postgres sometimes assumes tags in the 10k-50k range are large enough
  # for a post id index scan, when in reality a tag index bitmap scan would be
  # better.
  # The orders optimize_search may force a bitmap scan under: the id walks,
  # and the original date's (index_posts_on_source_created_at_and_id_desc),
  # which is the HTML default. Timed on production 2026-11-23 (LIMIT 20,
  # undeleted): a 398k-post tag 0.8 ms by the posted index against 0.3 ms by
  # id, a 30k tag 12 ms against 9.6 ms, 2k and 150-post tags the same bitmap
  # plan either way; so the planner's choice stands and only this method's
  # timeout fallback applies, as it does to id.
  OPTIMIZED_ORDERS = [
    ["posts.id desc"], ["posts.id asc"],
    ["posts.source_created_at desc, posts.id desc"], ["posts.source_created_at asc, posts.id asc"],
  ].freeze

  # The threshold is 0 on purpose (coordinator #2935, 2026-12-22). The default
  # small_search_threshold is nil and the fork sets none, so paginated_posts
  # passes nil.to_i, 0, and 0.present? keeps this method on: a counted search
  # is never forced small (but for a deprecated tag), and an uncounted one --
  # the gallery's chunks and JSON pass count: nil -- gets the 1 s try before
  # the small_search fallback. Honouring nil would switch that fallback off.
  # Timed on production 2026-12-22: eight sparse pairs of large tags (41k-261k
  # posts each, 352-2644 in common) read a chunk in 22-316 ms under the 1 s
  # timeout, all 40 rows, none fell back; post-page neighbour reads took
  # 1.9-5.2 ms by bitmap scan. A higher threshold buys nothing measured.
  def optimize_search(relation, post_count, small_search_threshold)
    return relation unless small_search_threshold.present?

    order_values = relation.order_values.map { |order| order.try(:to_sql) || order.to_s }.map(&:downcase)
    return relation unless order_values.in?(OPTIMIZED_ORDERS)

    if post_query.is_empty_search?
      # If there are no tags in the search, then treat it normally because forcing a bitmap scan wouldn't be beneficial.
      posts = relation
    elsif post_count.nil?
      # If post_count is nil, then the search took too long to count and we don't
      # know whether it's large or small. First we try it normally assuming it's
      # large, then if that times out we try again assuming it's small.
      posts = Post.with_timeout(1000) { relation.load }
      posts = small_search(relation) if posts.nil?
    elsif post_count <= small_search_threshold
      # Otherwise if we know the search is small, then treat it as a small search.
      posts = small_search(relation)
    elsif post_query.tags.any?(&:is_deprecated?)
      # If the search contains a deprecated tag, then assume the tag is small, even if it's over the threshold. Most
      # deprecated tags are small enough that a bitmap scan is faster than a sequential scan.
      posts = small_search(relation)
    else
      # Otherwise if we know it's large, treat it normally
      posts = relation
    end

    posts
  end

  # Perform a search, forcing Postgres to do a bitmap scan on the tags index.
  # https://www.postgresql.org/docs/current/runtime-config-query.html
  def small_search(relation)
    Post.transaction do
      Post.connection.execute("SET LOCAL enable_seqscan = off")
      Post.connection.execute("SET LOCAL enable_indexscan = off")
      relation.load
    end
  end
end
