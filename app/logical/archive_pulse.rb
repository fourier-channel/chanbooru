# frozen_string_literal: true

# The archive's vital signs, for a visitor who cannot see the pictures.
#
# 41chan is closed, and the pictures behind the gate stay behind it. That leaves
# a stranger with no way to tell a live, filling archive from an empty shell
# with a nice stylesheet -- and those two things should not look the same. These
# are the numbers that distinguish them: how much is in here, how many tags it
# has been sorted under, and how long ago the last one arrived.
#
# The post count is the archive's total, the same for every viewer (operator,
# 2026-10-17: counts are a non issue -- "People will understand that not every
# post is going to be visible"). It was viewer-scoped, and the scoped count
# over 1.2M posts took over 10 s, past the strip's timeout, so the strip showed
# no post count at all. The tag count and the newest upload stay scoped to the
# viewer: tag NAMES are hidden by their own rules (Tag.visible_to).
class ArchivePulse
  # Long enough that a page load never pays for these, short enough that "four
  # minutes ago" is not a lie by the time it is read. The freshness of the
  # newest-upload stamp is the whole point of showing it.
  CACHE_TTL = 2.minutes

  # These run for anonymous visitors on the site's front page, which is the
  # request most likely to arrive in a crowd. A stat that cannot be computed
  # quickly is dropped from the strip rather than allowed to hold the page.
  QUERY_TIMEOUT_MS = 2_000

  # The pace of uploads, for "when is the next one". Nothing schedules the next
  # upload: sampling's poster runs a pass, sleeps two minutes once it has
  # drained, and posts whatever the taggers have cleared by then -- measured
  # 2026-09-25, a pass every 173-210s posting 2-15 -- and the tunnel posts when
  # someone posts in Matrix. So the next one is read off the rhythm of the last
  # few. Posts closer together than BURST_GAP are one pass; the pace is the
  # median gap between pass STARTS over the last CADENCE_PASSES of them.
  BURST_GAP = 60.seconds
  CADENCE_WINDOW = 2.hours
  CADENCE_SAMPLE = 300
  CADENCE_PASSES = 10
  CADENCE_MIN_GAPS = 4

  # A pass lasts seconds and comes round in minutes; a two-minute cache would
  # be most of a cycle stale by the time it was read.
  CADENCE_TTL = 30.seconds

  attr_reader :viewer

  # A nil viewer resolves to anonymous rather than raising. Same rule as the
  # gating: the unknown-viewer case has to fall towards showing less, and
  # anonymous is the smallest view of the archive there is.
  def initialize(viewer:)
    @viewer = viewer || User.anonymous
  end

  # @return [Integer, nil] posts this viewer could reach, or nil if not countable
  def posts
    @posts ||= cached("posts") { post_query.fast_count(timeout: QUERY_TIMEOUT_MS) }
  end

  # Whether there is anything at all to print. Any one stat surviving is enough:
  # a strip reading "48 tags -- last upload 4 minutes ago" still makes the point
  # if the post count happened to time out.
  def any?
    posts.to_i.positive? || tags.to_i.positive? || newest_at.present?
  end

  # Tags that are actually on something. The full tags table includes every name
  # ever typed and then removed, which would overstate the archive by counting
  # its own history.
  def tags
    @tags ||= cached("tags") { Tag.visible_to(viewer).where(post_count: 1..).count }
  end

  # @return [ActiveSupport::TimeWithZone, nil] when the most recent reachable
  #   post arrived.
  def newest_at
    @newest_at ||= cached("newest_at") do
      Post.with_timeout(QUERY_TIMEOUT_MS) { post_query.posts.maximum(:created_at) }
    end
  end

  # @return [Hash, nil] {last_at:, burst_at:, every:} -- the newest upload, when
  #   the pass it belongs to began, and the usual seconds between passes -- or
  #   nil when there are too few recent passes to call it a pace. Read over the
  #   posts this viewer can reach: the pace of the gated set says as much about
  #   its volume as a count would.
  def cadence
    @cadence ||= cached("cadence", CADENCE_TTL) do
      times = Post.with_timeout(QUERY_TIMEOUT_MS) do
        post_query.posts.where(created_at: CADENCE_WINDOW.ago..).reorder(created_at: :desc).limit(CADENCE_SAMPLE).pluck(:created_at)
      end
      starts = times.reverse.chunk_while { |a, b| b - a < BURST_GAP }.map(&:first)
      gaps = starts.each_cons(2).map { |a, b| (b - a).round }.last(CADENCE_PASSES)
      { last_at: times.first, burst_at: starts.last, every: gaps.sort[gaps.size / 2] } if gaps.size >= CADENCE_MIN_GAPS
    end
  end

  private

  # An empty search, narrowed by the viewer's safe mode and the gating rules.
  #
  # with_implicit_metatags is load-bearing for #newest_at and #cadence: without
  # it the newest upload would be read off posts the viewer may not see. Its
  # count estimates the search as typed (PostQuery#estimated_count), which is
  # the archive's total.
  def post_query
    @post_query ||= PostQuery.normalize("", current_user: viewer).with_implicit_metatags
  end

  # Keyed by viewer level rather than by user: the numbers differ between a
  # stranger and a member because the gating does, but they do not differ
  # between two strangers, and a per-user key would make this cache useless for
  # the audience it exists for.
  #
  # And by WHAT IS HIDDEN from the viewer by id or by name beyond their level
  # (2026-10-08): a creator's panel and a claimant's own creator tags make two
  # viewers at one level see different archives -- a member of a creator's
  # group sees posts a stranger does not -- and the first viewer's count and
  # "last upload" would otherwise be served to the other, saying that hidden
  # posts exist and when they arrived. A digest of the viewer's hidden post
  # ids (which also decide the tag names hidden with them) and hidden creator
  # prefix names, so two strangers still share an entry. And of the gated
  # posts gate 1 lets a viewer without sees_restricted_posts see (Post.gated_allowed_ids,
  # 2026-10-13: a creator's allow or their own upload), or one member a
  # creator named would be served another's count, or the reverse.
  def cached(name, ttl = CACHE_TTL, &)
    # Whether gate 1 holds for the viewer (the account flag, not the level),
    # whether jailed and banished posts are withheld (the pipeline sees them;
    # TagBanishment.withholds_posts_from?), and the flagged posts this viewer
    # is denied (hidden_digest).
    Cache.get("archive-pulse/#{name}/#{viewer.level}/#{viewer.sees_restricted_posts? ? "restricted" : "gated"}/#{TagBanishment.withholds_posts_from?(viewer) ? "withheld" : "all"}/#{hidden_digest}", ttl, race_condition_ttl: [ttl, 30.seconds].min, &)
  rescue ActiveRecord::QueryCanceled, ActiveRecord::StatementInvalid
    # A stat that timed out is omitted, not zero. Reporting zero posts because a
    # count was slow would tell the visitor the opposite of the truth.
    nil
  end

  def hidden_digest
    @hidden_digest ||= Cache.hash([CreatorVisibility.hidden_ids_literal(viewer), CreatorPrefixes.hidden_tag_names_for(viewer).sort, hidden_flagged_digest_part, Post.gated_allowed_ids_literal(viewer)].to_json)
  end

  # The flagged posts this viewer is denied, as what decides them: the
  # names, and for a posting bot its own uploads excepted. Not the ids
  # (24,154 on production, 2026-12-02): every viewer with the same names and
  # mode is denied the same posts.
  def hidden_flagged_digest_part
    mode = TagQuarantine.flagged_posts_visible_to(viewer)
    [mode, (mode == :own) ? viewer.id : nil, CreatorVisibility.name_hiding_flagged(viewer)]
  end
end
