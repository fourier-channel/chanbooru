# frozen_string_literal: true

# MEMBERS ONLY: the one refusal a signed-out visitor gets from a page that is
# for members, and the rule that every listing naming posts is such a page.
#
# THE REFUSAL is the 404 a hidden post gets (ActiveRecord::RecordNotFound,
# rendered by ApplicationController as "That record was not found."), the
# same answer the retired sections give: a 403 or a redirect to /login would
# confirm there is something there. It was first written inline for
# /creator_prefixes (operator, 2026-10-07); it lives here so a second
# members-only page is the same page, not a second rule.
#
# THE LISTING RULE (operator, 2026-10-07): "An anonymous viewer is not
# supposed to be paging through all of the content 20 posts at a time." The
# browsing cap held /posts to one page, but then nothing else asked it.
# Measured on production that day as a signed-out
# visitor: /explore/posts/popular answered every page, every date and any
# `limit=` (walking ?date= backwards enumerates the whole booru at page 1);
# /artist_commentaries?page=2 answered 40 posts with previews and their source
# lines; /post_approvals?page=2 22 posts with previews; /favorites,
# /post_events, /post_votes, /post_appeals, /post_flags, /post_replacements,
# /favorite_groups and /uploads all answered 200.
#
# Where it is asked, so a listing added later gets it without knowing:
#
# - ApplicationRecord.paginated_search, the one place every index door
#   passes, for every model whose rows name posts (`names_posts?`: any model
#   that belongs_to :post, plus the ones that name posts another way and say
#   so by overriding it). The same family without_hidden_posts covers.
# - The few doors that list posts without paginated_search, by hand:
#   /explore/posts/popular, /pools/gallery, a pool's and a favorite group's
#   page of posts, /comments grouped by post, /iqdb_queries,
#   /recommended_posts and /moderator/dashboard.
#
# A post's own page, /posts and the landing page are not listings in this
# sense and are untouched; a post's page answers by Post#hidden_from?. A
# signed-in member at ANY level sees exactly what they saw before.
#
# TWO RULES, ONE FACT EACH (ACCOUNT_LIMITS.md section 4). This module decides
# PRESENCE -- which doors, and which posts, a visitor with no account and no
# Matrix identity reaches at all -- and refuses with 404. The browsing tier
# decides REACH -- one page of every list, 20 at most, no cursor, no walking
# -- for everyone below full browsing (signed out, Matrix-only, Restricted),
# and refuses with 410 (PaginationExtension#paginate, the walkers). Neither
# says what the other says: a signed-out page=2 or cursor is the tier's.
module MembersOnly
  module_function

  # Signed in, at any level. The anonymous user is the only non-member.
  def member?(user)
    user.present? && !user.is_anonymous?
  end

  # Refuse a non-member with the hidden-post 404.
  def require!(user)
    raise ActiveRecord::RecordNotFound unless member?(user)
  end

  # Is this user shown listings that name posts? See the config switch for
  # why it is off under test.
  def sees_post_listings?(user)
    !Danbooru.config.post_listings_members_only? || member?(user)
  end

  # The listing rule: refuse a non-member a listing that names posts.
  def post_listing!(user)
    raise ActiveRecord::RecordNotFound unless sees_post_listings?(user)
  end

  # ---------------------------------------------------------------------------
  # DEFAULT-DENY FOR A SIGNED-OUT VIEWER (operator, 2026-10-07: "I'm trying to
  # solidify the view surfaces and keep finding new ways for danbooru to show
  # every single post to whoever bothered to ask.")
  #
  # The listing rule above closed the doors somebody had found. This closes
  # the ones nobody has found yet: a signed-out viewer is refused EVERY
  # controller action except the ones on ANONYMOUS_DOORS below, with the same
  # 404 as require!. A route added later is closed until someone adds it here
  # on purpose, with a reason. anonymous_default_deny_test walks the whole
  # routes table to hold that.
  #
  # WHO IS SIGNED OUT. No booru session, no API key, AND no verified Matrix
  # identity (X-Fourier-Identity, which only the reverse proxy sets, from
  # fourier-auth's session). The Matrix half is not a loophole, it is the
  # existing definition: the reverse proxy already treats a fourier_session
  # as signed in ("Signed-in readers carry the booru session cookie or the
  # fourier one"), and Technetium reads the booru with that session alone --
  # its live tag read, the CSRF scrape, the session card, sign-out. Everyone
  # signed in either way is untouched by this rule and gets exactly what they
  # got before.
  #
  # THE REFUSAL is raised from ApplicationController#refuse_anonymous_off_the_list,
  # right after the user is loaded and before anything else can answer, and
  # from GoodJob's dashboard controller (which does not inherit
  # ApplicationController). It is announced as anonymous_refused.members_only
  # so the routes-table test can tell this refusal from a 404 for a missing
  # record.
  #
  # FORMAT IS PART OF THE DOOR. A door names the formats it is open in, so
  # opening the post page did not also open /posts/1.json, and opening the
  # gallery did not open /posts.atom.
  #
  # NARROWED DOORS. Two pages a signed-out viewer needs would enumerate the
  # booru if they were simply open; each names the rule that narrows it:
  #
  #   :anonymous_post_listing  /posts is the newest posts, or one featured
  #                            creator's page 1, and nothing else.
  #   :anonymous_shown_post    a post's page only for a post the site has
  #                            shown a signed-out viewer (anonymous_shown_post?).
  #
  # The list, top to bottom. "Who calls it" is the reason the door exists.
  ANONYMOUS_DOORS = {
    # --- the front page ------------------------------------------------------
    "landing#show" => { formats: %i[html], why: "the front page, and the Open Graph tags a link unfurler (Discordbot) reads; its carousel is the live anonymous draw, on purpose (operator, 2026-10-08)" },
    "landing#slides" => { formats: %i[json], why: "the front page's 5-minute fresh draw. Operator, 2026-10-08: \"The landing carousel was the Anonymous draw, purposely. It let me choose creators to show off without opening the whole booru.\" Its scope is the rows the operator configured" },
    "landing#preference" => { formats: %i[html], why: "the front page's 'Skip this next time' form; sets a cookie on this browser and redirects, names nothing" },
    "creator_galleries#show" => { formats: %i[html], why: "a creator's page, promoted or not (operator, 2026-10-23): the front page's Promoted Creators links there, and a claimed character's pill. It grants only the posts it drew, fresh (CreatorGalleriesController#grant_anonymous_draw); a page not private also lets the posts its creator placed through Gate 3 for everyone, fresh (operator, 2026-11-01; remember_placed); the list of pages stays shut" },
    "modulation#creator_activity" => { formats: %i[json], why: "creator_lamps.js re-reads the activity lamps on the front page's creator pills; booleans for names the caller sent" },

    # --- browsing: the newest posts, and the posts the site showed -----------
    "posts#index" => { formats: %i[html json], narrow: :anonymous_post_listing, why: "the gallery's first page (html), and fourier-auth's media visibility ask, GET /posts.json?tags=md5:... asked anonymously first (json)" },
    "posts#show" => { formats: %i[html], narrow: :anonymous_shown_post, why: "a slide or a gallery thumbnail clicked, and the hover tooltip (?variant=tooltip)" },
    "modulation#show" => { formats: %i[json], narrow: :anonymous_shown_post, why: "the post view's client-side move to the next post, for a post it may open" },
    "errors#show" => { formats: %i[svg], why: "the error card drawn in place of a picture that failed to load" },

    # --- signing in, signing out, registering, recovering ----------------------
    "sessions#new" => { formats: %i[html], why: "/login, and the popup login" },
    "sessions#create" => { formats: %i[html], why: "the login form's POST" },
    "sessions#verify_totp" => { formats: %i[html], why: "the second step of a 2FA login, before the session exists" },
    "sessions#done" => { formats: %i[html], why: "/login/done, where a popup login lands and closes itself" },
    "sessions#destroy" => { formats: :any, why: "sign out from a page whose session has already gone; the purge rectangle signs out first; names nothing" },
    "users#new" => { formats: %i[html], why: "the registration form an invite link opens (2026-09-11: refusing it broke registration for 16 hours)" },
    "users#create" => { formats: %i[html], why: "the registration form's POST" },
    "password_resets#show" => { formats: %i[html], why: "the 'forgot password' form" },
    "password_resets#create" => { formats: %i[html], why: "the 'forgot password' form's POST" },
    "password_resets#edit" => { formats: %i[html], why: "the reset link from the email, signed; and the one-time password link an administrator sends (?reveal=, PasswordReveal), opened by a person locked out of their account" },
    "password_resets#update" => { formats: %i[html], why: "the new password's POST, signed; and the one-time password link's button, which shows the password once" },
    "emails#verify" => { formats: %i[html], why: "the verification link from the welcome email, opened wherever it is opened" },
    "maintenance/user/email_notifications#show" => { formats: %i[html], why: "the unsubscribe link in an email" },
    "maintenance/user/email_notifications#create" => { formats: :any, why: "one-click unsubscribe, POSTed by the mail provider (RFC 8058), signed" },
    "maintenance/user/email_notifications#destroy" => { formats: :any, why: "the unsubscribe link's DELETE form, signed" },
    "fourier_identity#show" => { formats: %i[json], why: "the login page's Matrix panel polls 'am I linked yet' before any session exists" },

    # --- the header's own chrome, on every page a signed-out viewer can see ---
    "modulation_session#status" => { formats: %i[json], why: "the Manage Session bar's monitors; reports only what the caller's own request proves" },
    "modulation_session#purge" => { formats: :any, why: "the purge rectangle, the server's half: expires this host's gate cookie and clears this origin's data" },
    "modulation_session#matrix_logout" => { formats: :any, why: "the session bar's sign-out, force-deleting the gate cookie on this host" },
    "modulation_settings#update" => { formats: %i[json], why: "the session bar's open state and the front page's hero band, kept in the signed-out viewer's own session; and the header blocklist's edits, checked against the list the browser holds" },
    "static#keyboard_shortcuts" => { formats: %i[html], why: "the '?' key's shortcut sheet" },

    # --- the footer, and what machines ask for ---------------------------------
    "static#terms_of_service" => { formats: %i[html], why: "the footer's Terms link (Privacy is PIP2 on 41chan.net, a router redirect)" },
    "static#contact" => { formats: %i[html], why: "the footer's Contact link" },
    "robots#index" => { formats: %i[text], why: "robots.txt, which crawlers read before anything else" },
    "health#show" => { formats: :any, why: "/up, the container health check" },
    "health#postgres" => { formats: :any, why: "/up/postgres, the database health check" },
    "health#redis" => { formats: :any, why: "/up/redis, the cache health check" },
  }.freeze

  # Is the default-deny rule in force? See the config switch for why it is
  # off under test.
  def default_deny?
    Danbooru.config.anonymous_default_deny?
  end

  # The note beside a post count a signed-out visitor sees (operator,
  # 2026-12-06: "it's fine to leave as is for now, with a note that signed in
  # viewers are not limited"). The count is the search's or the tag's own,
  # not what the viewer may see (PostQuery#estimated_count, ruled 2026-10-17),
  # and a signed-out visitor sees rating g only, so "259 posts in this search"
  # stood over 17 tiles. Drawn by the Modulation pager (GallerySurface) and
  # the classic header (posts/index, the artist summary).
  SIGNED_OUT_COUNT_NOTE = "Signed out, some are hidden; signed-in viewers aren't limited this way."

  # @return [String, nil] the note, for a signed-out visitor only
  def count_note(user, request)
    SIGNED_OUT_COUNT_NOTE if default_deny? && signed_out?(user, request)
  end

  # Signed out in every sense this site knows: no booru account (session or
  # API key) and no verified Matrix identity. `user` may be nil for an action
  # that loads no user (HealthController's anonymous_only).
  def signed_out?(user, request)
    !member?(user) && FourierIdentity.current(request).blank?
  end

  # The format a door is matched on. A browser asking for */* gets html, as
  # ApplicationController#set_variant decides it later; a format Rails does
  # not know matches nothing.
  def request_format(request)
    format = request.format
    return :html if format.nil? || format == Mime::ALL

    format.symbol
  end

  def door_for(controller_path, action_name)
    ANONYMOUS_DOORS["#{controller_path}##{action_name}"]
  end

  # Would a signed-out viewer get past the list to this door, in html? For a
  # link or a pill deciding whether to offer itself.
  def offers?(user, request, door)
    return true unless default_deny? && signed_out?(user, request)

    entry = ANONYMOUS_DOORS[door]
    entry.present? && entry[:narrow].nil? && (entry[:formats] == :any || entry[:formats].include?(:html))
  end

  # THE GATE. Refuse a signed-out viewer anything not on the list, in a format
  # the door is not open in, or outside a narrowed door's narrowing.
  def admit!(controller)
    return unless default_deny?

    request = controller.request
    return unless signed_out?(CurrentUser.user, request)

    key = "#{controller.controller_path}##{controller.action_name}"
    entry = ANONYMOUS_DOORS[key]
    refuse!(key, :off_the_list) if entry.nil?
    refuse!(key, :wrong_format) unless entry[:formats] == :any || entry[:formats].include?(request_format(request))
    refuse!(key, :narrowed) if entry[:narrow] && !send(entry[:narrow], controller)
  end

  def refuse!(key, why)
    ActiveSupport::Notifications.instrument("anonymous_refused.members_only", door: key, why: why)
    raise ActiveRecord::RecordNotFound
  end

  # --- the narrowings ----------------------------------------------------------

  # /posts for a signed-out viewer is THE NEWEST POSTS AND NOTHING ELSE.
  #
  # The browsing tier holds them to one page, but a tag query is a page 1 of
  # its own: /posts?tags=id:1..20, then id:21..40, walks the whole booru
  # without ever leaving page 1. Measured on production 2026-10-07 as a
  # signed-out visitor: id:1..20, id:21..40 and order:random all answered 200.
  #
  # What a signed-out viewer may pass, exactly:
  #   - no tags at all (`tags`, `post[tags]` blank) -- the newest posts;
  #   - in html ONLY, `tags=<one tag>` where that tag is on an ENABLED
  #     landing row's tag list (anonymous_featured_tags): the page a featured
  #     creator's pill on the front page links to. One term, nothing else --
  #     the rows are the operator's choice of what to show off (2026-10-08);
  #   - page, limit, size, show_votes, variant, anchor and before -- which
  #     are the browsing tier's to bound (one page, 20 at most, no cursor;
  #     PaginationExtension#paginate), not this rule's;
  #   - in json ONLY, `tags=md5:<32 hex>[,<32 hex>...]` (up to the 20 rows a
  #     restricted page holds, fourier-auth's MAX_BATCH) with
  #     `only=md5,is_deleted,source` and `limit`, and NO other parameter but
  #     `media_door` and `matrix_id` (fourier-auth's ask for a Matrix
  #     reader, MediaDoorAsk; from any other peer, or with any other
  #     value, they are ignored there, so the ask stays a stranger's):
  #     fourier-auth's media gate asks exactly that, anonymously, before
  #     every picture it releases (booru-visibility.js), and treats any
  #     non-200 as "booru unavailable" -- refusing it would black out every
  #     picture for everyone. The fields are PINNED because an md5 is not a
  #     secret: 4chan's archives publish one for every image, so an md5 ask
  #     free to pick its own `only=` read any post's tags twenty at a time.
  #     The three fields say only "a post the asker may see holds this file".
  #     The ask is admitted on its shape alone (anonymous_md5_ask?); which
  #     rows it answers is anonymous_md5_rows: a post the site has shown
  #     signed out, and nothing else.
  # Not `md5=` (a redirect to the post page), not `random=`. The Modulation
  # panel's remembered sort is not applied for them either (PostsController).
  ANONYMOUS_MD5_QUERY = /\Amd5:[0-9a-f]{32}(,[0-9a-f]{32}){0,19}\z/i
  ANONYMOUS_MD5_FIELDS = %w[is_deleted md5 source].freeze
  ANONYMOUS_MD5_PARAMS = %w[tags only limit media_door matrix_id].freeze

  def anonymous_post_listing(controller)
    params = controller.params
    tags = (params[:tags].presence || params.dig(:post, :tags)).to_s.strip
    return false if params[:md5].present? || params[:random].present?
    return true if tags.empty?

    case request_format(controller.request)
    when :json then anonymous_md5_ask?(controller.request, tags)
    when :html then anonymous_featured_tags.include?(tags)
    else false
    end
  end

  def anonymous_md5_ask?(request, tags)
    query = request.query_parameters
    tags.match?(ANONYMOUS_MD5_QUERY) &&
      (query.keys - ANONYMOUS_MD5_PARAMS).empty? &&
      query["only"].is_a?(String) && query["only"].split(",").sort == ANONYMOUS_MD5_FIELDS
  end

  # THE SIGNED-OUT IMAGE FOLLOWS THE SIGNED-OUT PAGE (operator, 2026-10-13/14).
  # An admitted md5 ask answers a row only for a post the site has already
  # shown a signed-out viewer -- exactly the posts whose page opens signed out
  # (anonymous_shown_post?) -- and leaves every other md5 out, gated or not.
  # fourier-auth reads an absent md5 as refused and then asks again as the
  # reader's own booru session, so a signed-in reader is unaffected.
  #
  # And for a post placed on a public creator's page (placed_ids): its
  # image is public while the grant is fresh, whoever opened the page
  # (operator, 2026-11-01: "not scoped to any given user"), so a signed-in
  # view of the page is enough for a tokenless image request, which asks
  # this. A Matrix reader outside the rooms is asked about as themselves
  # instead (MediaDoorAsk, `hidden_outside_rooms`). Its post page still opens
  # signed out only for what a signed-out view drew.
  #
  # Both modes' shown sets count. The ask runs in safe mode since 2026-11-08
  # (gate 10), so its search keeps rating g alone, whatever a set holds.
  # One batch (up to 20 rows) costs four cache reads and two cached newest
  # pages, whatever the batch holds; the rows kept are then
  # read back by primary key, so the answer renders as any other search does.
  def anonymous_md5_rows(posts)
    shown = anonymous_shown_ids_in_either_mode | placed_ids
    posts.where(id: posts.map(&:id).select { |id| shown.include?(id) })
  end

  def anonymous_shown_ids_in_either_mode
    [true, false].flat_map { |safe_mode| [*anonymous_recent_shown_ids(safe_mode), *anonymous_newest_ids(safe_mode)] }.to_set
  end

  # Every tag on an enabled landing row's list: today the Featured
  # Creators. Read fresh, so disabling a row closes its pages at once.
  def anonymous_featured_tags
    LandingCategory.configured.select { |row| row.enabled? && row.kind == "tags" }.flat_map(&:tags).to_set
  end

  # THE FRONT PAGE, AS SERVED TO A SIGNED-OUT VIEWER (LandingController).
  # The draw itself is the members' draw (operator, 2026-10-08). Two things
  # change on the way out: what was served is remembered, so a slide clicked
  # opens its post (the same record the gallery's first page writes), and a
  # creator's link is kept only where it leads to a door open to them -- a
  # featured creator's tag page. Any other credit (another artist's search,
  # an uploader's page) is sent without a url and draws as an unlinked pill.
  def anonymous_landing(categories, safe_mode:)
    featured = anonymous_featured_tags
    remember_shown_to_anonymous(categories.flat_map { |c| c[:slides].map { |slide| slide[:id] } }.grep(Integer), safe_mode: safe_mode)

    categories.map do |category|
      slides = category[:slides].map do |slide|
        creator = slide[:creator]
        next slide if creator.nil? || (creator[:tag].present? && featured.include?(creator[:tag]))

        slide.merge(creator: creator.merge(url: nil))
      end
      category.merge(slides: slides)
    end
  end

  # A post's page for a post the site has shown a signed-out viewer: on a
  # gallery page, a front-page draw or a creator's page served to
  # one within the last hour or two, or on the gallery's first page now.
  # Walking /posts/1, /posts/2...
  # was the same enumeration by another door (every id answered 200 on
  # 2026-10-07); a page reached from what the site showed still opens.
  def anonymous_shown_post(controller)
    id = Integer((controller.params[:id] || controller.params[:post_id]).to_s, 10, exception: false)
    id.present? && anonymous_shown_post?(id, safe_mode: CurrentUser.safe_mode?)
  end

  def anonymous_shown_post?(id, safe_mode:)
    anonymous_recent_shown_ids(safe_mode).include?(id) ||
      anonymous_newest_ids(safe_mode).include?(id)
  end

  # WHAT WAS SHOWN, ONE RECORD. Every page that shows a signed-out viewer
  # posts writes the ids it rendered here, into an hourly bucket: the
  # gallery (its first page, or a featured creator's page -- PostsController),
  # the front page's draw (anonymous_landing, for / and /landing/slides), its
  # Promoted Creators cards (LandingController, on / only), a creator's page
  # (CreatorGalleriesController#show, through anonymous_landing too) and an
  # error page's picture (ErrorPagePicture).
  # A post page reads this hour's and the last, so a thumbnail or a slide
  # clicked minutes later still opens after the page moved on. Nothing here
  # can be reached that one of those pages did not render.
  #
  # The cap keeps the most recently SHOWN ids: an id shown again moves to the
  # end, so a post every front page carries is never the first one dropped.
  #
  # A read-then-write, so two renders in the same instant can drop one
  # another's ids. Harmless here: every page that writes it serves the same
  # set to every signed-out viewer for minutes at a time, so the next render
  # writes the lost ids again. The cap is above an hour of front-page draws
  # (40 creators, 400 candidates, a redraw every 5 minutes).
  RECENT_SHOWN_TTL = 2.hours
  RECENT_SHOWN_CAP = 10_000

  def recent_shown_key(safe_mode, at)
    ["members_only", "anonymous_shown", safe_mode ? "safe" : "all", at.utc.strftime("%Y%m%d%H")]
  end

  def remember_shown_to_anonymous(ids, safe_mode:, now: Time.now)
    return if ids.empty?

    remember_in_bucket(recent_shown_key(safe_mode, now), ids, RECENT_SHOWN_CAP)
  end

  def anonymous_recent_shown_ids(safe_mode, now: Time.now)
    [now, now - 1.hour].flat_map { |at| Rails.cache.read(recent_shown_key(safe_mode, at)).to_a }.to_set
  end

  # WHAT WAS PLACED, THE SECOND RECORD (operator, 2026-11-01: "Images a user
  # places on their public gallery is considered a whitelist for those posts
  # that lets them through Gate 3 (specifically). Just as with all other
  # signed-out content, the authorizations are temporary.")
  #
  # The posts the creator placed on a page that is not private -- hero picks,
  # miniband posts, the banner, the Tuner's pictures, as stored
  # (CreatorGalleryLayout#placed_post_ids) -- written by any view of it,
  # signed in or out (CreatorGalleriesController#show; operator, 2026-11-01:
  # "not scoped to any given user"), BEFORE the draw, so the draw sees the
  # grant. Kept as the shown record is kept: an hourly bucket, read for
  # this hour and the last, two hours at most, the most recently placed kept
  # under the cap. One record for both safe modes: Gate 3 has nothing to do
  # with safe mode.
  #
  # Read by Gate 3 (MatrixViewerRooms.placed_grant), for every viewer, and by
  # the image door's asks (anonymous_md5_rows, MediaDoorAsk). Only the posts Gate 3
  # could hide are written -- a post that is not a Matrix post ({0}) is never
  # asked about rooms -- so the list every search inlines is as long as the
  # Matrix posts placed. The cap
  # is per bucket, and a read is two buckets: at most 4,000 ids, a literal of
  # about 30 KB, in practice far less, since a page viewed in both hours is
  # the same ids twice. A view writes its own page's posts again before
  # drawing, so only a later click on a page that fell out is refused.
  PLACED_CAP = 2_000

  def placed_key(at)
    ["members_only", "gate3_placed", at.utc.strftime("%Y%m%d%H")]
  end

  def remember_placed(ids, now: Time.current)
    return if ids.empty?

    # In the order given, not the order the rows come back in: the bucket
    # keeps the most recently placed last, so its order is the record.
    found = Post.where(id: ids).where.not("posts.room_ids = '{#{MatrixViewerRooms::NOT_MATRIX}}'::integer[]").pluck(:id).to_set
    matrix = ids.map(&:to_i).select { |id| found.include?(id) }
    return if matrix.empty?

    remember_in_bucket(placed_key(now), matrix, PLACED_CAP)
    CreatorVisibility.forget(MatrixViewerRooms::PLACED_GRANT)
  end

  def placed_ids(now: Time.current)
    [now, now - 1.hour].flat_map { |at| Rails.cache.read(placed_key(at)).to_a }.to_set
  end

  def remember_in_bucket(key, ids, cap)
    Rails.cache.write(key, ((Rails.cache.read(key).to_a - ids.to_a) + ids.to_a.uniq).last(cap), expires_in: RECENT_SHOWN_TTL)
  end

  # The gallery's first page as it is now, for a link opened without the
  # gallery having been loaded (a member's link opened signed out). Thirty
  # seconds of cache: a crawler walking ids must not cost a search each.
  # Searched in the mode it is cached under, not the asking request's: the
  # md5 ask reads both modes from one request.
  #
  # Fork, incident 2026-10-19 (fourier-auth's md5 asks, signed out first for
  # every image, timing out in bursts). Built as the gallery builds it, this
  # page cost 0.47 s on production -- the pluck of every hidden creator-prefix
  # post id and its ~530 KB literal -- and every signed-out ask arriving after
  # it expired rebuilt it, in both modes. Now:
  #   - built with no count, as the md5 ask itself is
  #     (PostSets::Post#counts_results?), the hidden tags its one row filter as on
  #     every implicit search (md5_ask_test), its 20 rows walked off the
  #     (source_created_at, id) index in the listing's own default order
  #     (PostQuery::LISTING_DEFAULT_ORDER), so it holds what the gallery's
  #     first page shows;
  #   - race_condition_ttl: the first ask after the 30 s rebuilds it while
  #     an ask arriving meanwhile is served the ids just expired. Five
  #     minutes, the most the Redis store keeps an entry past its expiry, so
  #     a burst after a quiet spell is covered too. Best-effort, not a lock:
  #     asks that read it in the same instant, before the first has put the
  #     stale copy back, rebuild it as well (3 of 4 did on dev, 2026-10-19),
  #     which the row filter makes a few ms each. Stale only while a
  #     rebuild is in flight -- or, after one that failed, for up to those
  #     five minutes, when the next ask tries again -- and only ever ids
  #     that were on this page minutes before: a signed-out md5 ask still
  #     keeps a row only for a post its own search finds visible, and a
  #     post page still asks Post#hidden_from?.
  def anonymous_newest_ids(safe_mode)
    Rails.cache.fetch(["members_only", "anonymous_newest", safe_mode ? "safe" : "all"], expires_in: 30.seconds, race_condition_ttl: 5.minutes) do
      anonymous = User.anonymous
      CurrentUser.set(safe_mode: safe_mode) do
        query = PostQuery.normalize(nil, current_user: anonymous, safe_mode: safe_mode, default_order: PostQuery::LISTING_DEFAULT_ORDER).with_implicit_metatags
        query.paginated_posts(1, count: nil, includes: nil, limit: anonymous.per_page, viewer: anonymous).map(&:id)
      end
    end.to_set
  end
end
