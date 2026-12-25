# frozen_string_literal: true

# Receives per-tag provenance at post creation and records it in
# the fourier_tag_sources sidecar (the redesigned tag buckets). The posting
# bots only (fourier-sampling and fourier-tunnel: posting_bot?, below).
# POST /fourier/posts/:post_id/tag_sources
#   { creator: [], auto: [], both: [], meta: [], pending: [], spectrum: [], hydra: [] }
# POST /posts/tag_source_models -- model bits only, for posts already recorded.
#
# GATE 3 FOR POSTS, piece B (fourier-basis docs/design/GATE3_MATRIX_POSTS.md):
# create also takes an optional "mxc" -- another address of the post's image,
# a re-upload of the same bytes the tunnel mapped to the post by md5 -- and
# records it (PostMxc, 'alias'), answering {"mxc": {"accepted": true}} or
# {"mxc": {"accepted": false, "reason": "no_such_post"|"mxc_mapped_elsewhere"}}.
# A body carrying ONLY the mxc (the tunnel's duplicate path) changes no tag.
# Without an mxc the route answers exactly as before.
#
# ROOM LINKS (operator, 2026-11-24): create also takes a "room" ALONE (with an
# optional "source": "backfill") -- the Matrix room a posting bot sent a link
# to the post into -- and records it (PostRoomLink), answering
# {"room": {"accepted": true}} or {"room": {"accepted": false, "reason":
# "no_such_post"}}. It changes no tag and never touches posts.room_ids.
class FourierTagSourcesController < ApplicationController
  # EVERY key create permits must be listed here too. A JSON body's top-level
  # keys reach params[:fourier_tag_source] only if they are wrapped, and
  # spectrum and hydra were not: the lamp's model bits were dropped for every
  # post from the day the lamp shipped (2026-09-20) until 2026-09-24.
  wrap_parameters :fourier_tag_source, include: %i[creator auto both meta pending oc spectrum hydra replace_creator]
  respond_to :json

  def create
    refuse_unless_posting_bot!
    skip_authorization # gated on refuse_unless_posting_bot! above, not a per-record Pundit policy

    return create_with_mxc if params.key?(:mxc)
    return create_with_room if params.key?(:room)

    # A post hidden from the bot is not writable by it and answers as a
    # missing one (R1, operator 2026-11-20): jailed, deleted past what the
    # bot may write, or carrying a flagged tag (TagQuarantine) it did not
    # upload -- its own flagged uploads stay its own, so its tagging keeps
    # working (Post#hidden_as_flagged?).
    post = Post.find_writable!(params[:post_id])
    render json: record_tag_sources(post), status: 200
  end

  # POST /posts/tag_source_models
  #   { posts: [{ post_id: 1, spectrum: [...], hydra: [...] }, ...] }   1 to 100 posts
  #
  # Which model reported each tag, for posts that already exist. The retag
  # timer in fourier-sampling adds hydra's tags to old posts, and create is no
  # way to say which model found them: it re-files buckets. This route ORs
  # model bits in, and makes a listed tag's private row the public both row
  # (the rules are on FourierTagSource.record_models!), so sending the same
  # body again changes nothing.
  #
  # Reads params[:posts] directly rather than through permit: nothing here is
  # mass-assigned, and this app answers an unpermitted key with a 403, which
  # would make a malformed body look like a refused login.
  def models
    refuse_unless_posting_bot!
    skip_authorization # gated on refuse_unless_posting_bot! above, as create is

    entries = params[:posts]
    limit = FourierTagSource::MAX_MODEL_POSTS
    unless entries.is_a?(Array) && entries.size.between?(1, limit) && entries.all?(ActionController::Parameters)
      return render json: {
        error: "posts must be a list of 1 to #{limit} objects",
        fix: "send {\"posts\": [{\"post_id\": 123, \"spectrum\": [...], \"hydra\": [...]}]}, split into batches of #{limit}",
      }, status: 422
    end

    bad = entries.find { |e| Integer(e[:post_id].to_s, 10, exception: false).nil? }
    if bad
      return render json: {
        error: "post_id must be an integer, got #{bad[:post_id].inspect}",
        fix: "send each post's numeric booru id as post_id",
      }, status: 422
    end

    parsed = entries.map do |e|
      { post_id: e[:post_id].to_s.to_i, spectrum: Array(e[:spectrum]).map(&:to_s), hydra: Array(e[:hydra]).map(&:to_s) }
    end
    render json: FourierTagSource.record_models!(parsed, CurrentUser.user), status: 200
  end

  # Read the tag buckets for a post. Default is the identity-gated view (the
  # post's creator sees its private creator tags -- FourierCreatorPrivacy --
  # and everyone else, moderators and admins included, sees public only). `?scope=public`
  # returns the machine-facing public projection whoever asks -- used by a bot to
  # refresh a duplicate image's Matrix state without leaking private tags -- for
  # any post the caller may see at all (below).
  def show
    skip_authorization
    post = Post.find(params[:post_id])
    # The doors PostsController#show shuts, shut here too, by either scope:
    # a deleted post answers nothing -- "not the page, not the tags, not the
    # id" -- and a gated post does not exist for a signed-out caller. This
    # read answered both until 2026-09-24: a jailed post's whole tag list, to
    # anyone. 404 as there, which every reader already takes as "no such post".
    # One rule, Post#hidden_from?: gated, deleted or jailed, under a hidden creator prefix, hidden by its creator.
    # A Matrix image's post withheld from a member of its rooms says so, still
    # as a 404: the door refuses them the image, and Technetium pops it out of
    # the room (operator, 2026-11-11). They saw it posted, so the post's
    # existence is no news to them; nothing else of it is answered.
    #
    # A JAILED one says so (operator, 2026-11-23): Technetium keeps its message
    # and draws "[This post has been deemed irrelevant.]" where the picture
    # was, instead of popping it. The word tells this reader nothing of the
    # image, which the door still refuses; the visibility push still carries
    # no reason. The tag alone counts, as it withholds the post alone.
    if post.hidden_from?(CurrentUser.user)
      raise ActiveRecord::RecordNotFound unless MediaDoorAsk.withheld?(post, CurrentUser.user)

      jailed = post.jailed? || post.has_tag?(Danbooru.config.troll_jail_tag)
      return render json: { success: false, withheld: true, jailed: jailed, message: "This post is hidden from you, so its picture is too" }, status: 404
    end
    # Safe mode withholds the post as the booru's own doors do (a plain 404,
    # nothing to pop), except inside the reader's own rooms, where the room
    # is the gate (CONTENT_GATING.md): Technetium reads the tags of an image
    # its reader was shown in the room.
    raise ActiveRecord::RecordNotFound if post.safeblocked? && !MediaDoorAsk.in_rooms_of?(post, CurrentUser.user)
    payload = if params[:scope] == "public"
                FourierTagSource.matrix_projection(post)
              else
                # The one place the shapes are joined: on the wire, where a
                # reader indexes by key rather than flattening values. Buckets,
                # lamps, categories, rating and a VIEWER-SAFE tag_string, so a
                # client can draw and edit a pool from this one request.
                FourierTagSource.live_read(post, CurrentUser.user, request: request).merge(card_acts(post).to_h)
              end
    render json: payload, status: :ok
  end

  private

  # The viewer's actions on this post as the booru card draws them
  # (PostCards#card_acts), for Technetium's pictures (#1339/#1340, A1): {acts:}
  # for a viewer who may act, nothing for anyone else. The resonance count
  # only to one who resonates and the score only to one who voted, as the
  # card shows them.
  def card_acts(post)
    acts = PostStripSurface.new(relation: [post], viewer: CurrentUser.user, query: nil).card_acts(post)
    return {} unless acts

    shown = acts.slice(:resonating, :vote, :vote_id).merge(fav_count: (acts[:fav_count] if acts[:resonating]), score: (acts[:score] if acts[:vote]))
    { acts: shown }
  end

  # Fork: both writes are the posting bots' alone, by name
  # (FourierCreatorPrivacy.posting_bot?), whatever an account's level (BUR
  # review 2026-10-19, M3). Gated on is_builder? they let any builder,
  # moderator or admin ask record_models! whether a creator's private row
  # exists ("inserted" against "skipped" for a tag on the post), read
  # create's `recorded` count, mint creator rows, and delete them with
  # replace_creator -- and a creator's private data is the creator's, with
  # no moderator or admin bypass (FourierCreatorPrivacy). Asked by name:
  # PostingAccounts.may_post? says yes to every account where posting is not
  # restricted to the bots.
  def refuse_unless_posting_bot!
    return if FourierCreatorPrivacy.posting_bot?(CurrentUser.user)

    raise User::PrivilegeError, "Tag provenance is recorded by the site's posting bots only, and this account is not one of them. " \
                                "Fix: send it from a posting bot's account (Danbooru.config.fourier_posting_bot_names)"
  end

  # create, carrying an mxc (see the header). A missing post -- or one
  # hidden from the bot, which answers as missing (R1, as create) -- records
  # nothing: 200 with no_such_post for an mxc-only body, the
  # route's own 404 (with the mxc's outcome) when a tag partition was sent,
  # since those tags were not recorded either.
  def create_with_mxc
    mxc = params[:mxc].to_s
    unless mxc.match?(MatrixMedia::MXC)
      return render json: { error: "mxc must be mxc://<server>/<media id>, got #{mxc.truncate(80).inspect}", fix: "send the re-upload's own mxc:// URI as \"mxc\"" }, status: 422
    end

    partition = params[:fourier_tag_source].present?
    post = Post.find_by(id: params[:post_id].to_s)
    if post.nil? || post.refuses_write_from?(CurrentUser.user)
      outcome = { accepted: false, reason: "no_such_post" }
      return render json: { success: false, error: "ActiveRecord::RecordNotFound", message: "That record was not found.", mxc: outcome }, status: 404 if partition

      return render json: { post_id: params[:post_id].to_i, mxc: outcome }, status: 200
    end

    body = partition ? record_tag_sources(post) : { post_id: post.id }
    result = PostMxc.record_alias!(post, mxc)
    body[:mxc] = (result == :accepted) ? { accepted: true } : { accepted: false, reason: result.to_s }
    render json: body, status: 200
  end

  # create, carrying a "room" and nothing else: the Matrix room a posting bot
  # sends (or sent, with "source": "backfill") a link to this post into
  # (PostRoomLink, see the header). Any post that exists is linked, one
  # hidden from the bot too, and answered the same: the link records the
  # bot's own act and tells it nothing of the post. A tag partition beside
  # the room is refused (422) rather than half-done.
  def create_with_room
    room = params[:room].to_s
    unless room.match?(MatrixRoom::ROOM_ID)
      return render json: { error: "room must be a Matrix room id (!opaque:server), got #{room.truncate(80).inspect}", fix: "send the id of the room the link was posted into, not an alias" }, status: 422
    end
    if params[:fourier_tag_source].present?
      return render json: { error: "a room link is sent on its own, and tags came with it", fix: "send the tags and the room as two requests" }, status: 422
    end

    source = params[:source].presence || PostRoomLink::LENS
    unless PostRoomLink::SOURCES.include?(source)
      return render json: { error: "source must be one of #{PostRoomLink::SOURCES.join(", ")}, got #{source.to_s.truncate(40).inspect}", fix: "omit it for a link sent now; send \"backfill\" for one sent before links were reported" }, status: 422
    end

    post = Post.find_by(id: params[:post_id].to_s)
    return render json: { post_id: params[:post_id].to_i, room: { accepted: false, reason: "no_such_post" } }, status: 200 if post.nil?

    PostRoomLink.record!(post, room, source: source)
    render json: { post_id: post.id, room: { accepted: true } }, status: 200
  end

  def record_tag_sources(post)
    sources = params.require(:fourier_tag_source).permit(:replace_creator, creator: [], auto: [], both: [], meta: [], pending: [], oc: [], spectrum: [], hydra: []).to_h
    # replace_creator: a RE-SCAN of the image's own metadata (the tunnel's
    # !rescan). The creator rows this post has are the previous read of the
    # same bytes, so they are dropped before the new read is written; without
    # that, an upsert can only add, and a name the old normaliser mangled
    # would sit beside its corrected self forever.
    replace = ActiveModel::Type::Boolean.new.cast(sources.delete("replace_creator"))
    not_declared = FourierTagSource.record_partition!(post, sources, CurrentUser.user, replace_creator: replace)
    FourierTagPropagation.fan_out!(post) # single write path -> fan out the public projection

    # Return the PUBLIC-SAFE projection so the caller writes the Matrix state
    # event from the canonical store rather than recomputing it -- private creator
    # tags never leave here. A name in `oc` the hub refused to declare is
    # named with why, never dropped in silence (FourierTagSource.
    # record_partition!): a name sent in `oc` alone -- the tunnel's "the
    # poster's own" -- that the recorded creator's rule does not pass, or the
    # recorded creator's own name that fails it. A name OFFERED (in `oc` and
    # the creator lists) that is neither the recorded creator's own nor an
    # established original character is not a refusal and is not named: it
    # stays the private creator row the tunnel also sent it as.
    {
      post_id: post.id,
      recorded: FourierTagSource.where(post_id: post.id).count,
      projection: FourierTagSource.matrix_projection(post),
      original_characters_not_declared: not_declared.presence,
    }.compact
  end
end
