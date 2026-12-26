# frozen_string_literal: true

# Serves the Modulation post view as JSON so the redesigned page can move
# post-to-post entirely client-side -- no full document reload. Read-only; the
# tag buckets come from FourierTagSource.for_viewer, so anonymous callers get
# only public tags and the creator-privacy gate is preserved.
class ModulationController < ApplicationController
  respond_to :json

  def show
    skip_authorization
    post = Post.find(params[:post_id])
    # The same two doors PostsController#show shuts, shut here for the same
    # reason it gives: "a deleted post answers nothing, by ANY door." This is a
    # door. It was open, and it answered 200 with status "deleted", the
    # deletion reason ("troll jail: troll"), the tag buckets and the meta --
    # and, for a deleted post carrying no gated tag, the real media src, since
    # Post#visible? never consults is_deleted. Measured against production
    # 2026-09-08 while the HTML page for the same id correctly 404'd.
    #
    # RecordNotFound rather than 403, again for the controller's own reason:
    # "there is something here you may not see" is itself the disclosure, and
    # troll jail exists so that there is nothing to point at.
    # One rule, Post#hidden_from?: gated, deleted or jailed, under a hidden creator prefix, hidden by its creator.
    raise ActiveRecord::RecordNotFound if post.hidden_from?(CurrentUser.user)
    raise ActiveRecord::RecordNotFound if post.safeblocked?
    # Q2's log (CreatorVisibility.log_admin_view): the Modulation viewer
    # moves post to post without loading a page, so it says when it OPENS a
    # post -- ?opened=1, sent when it shows a post whose payload carried
    # logs_admin_view. Its other fetches of this payload (the neighbours,
    # ahead of time; a refresh after a vote or a favourite) are not a view
    # and log nothing (review, 2026-10-08: each prefetch logged one).
    CreatorVisibility.log_admin_view(post, CurrentUser.user) if params[:opened].present?
    # ?prefetch=1: the page fetching this payload AHEAD of the viewer, as a
    # neighbour. Not a visit: random's trail never takes the post, and the
    # comment section (below the fold) is not rendered.
    # ?visit=1: the viewer landed on a post shown from its prefetch. Only what
    # that lacked -- random's preset, built as a visit, and the comments --
    # not the whole payload again (PostSurface#visit_payload).
    read = %i[visit prefetch].find { params[it].present? } || :full
    # ?view_as=: the page drawn as others see it (ViewAs), its steps fetched
    # here in the same mode. A post the stand-in cannot open answers as one
    # that is not there; the client then loads the page, whose banner says why.
    view_as = ViewAs.for(params[:view_as], viewer: CurrentUser.user, request: request, safe_mode: CurrentUser.safe_mode?)
    raise ActiveRecord::RecordNotFound if view_as&.absent_reason(post)

    settings = ModulationSetting.for_viewer(CurrentUser.user, session)
    build = proc do
      surface = PostSurface.new(post: post, viewer: CurrentUser.user, query: params[:q], settings: settings, session: session, request: CurrentUser.request, read: read)
      body = (read == :visit) ? surface.visit_payload : surface.payload
      (read == :prefetch) ? body : body.merge(comments_html: comments_html(post))
    end
    render json: view_as ? view_as.run(&build) : build.call, status: 200
  end

  # "Clear 'Random' History": forget the trail for this search, so the next
  # payload reseeds both directions. The viewer's own trail only -- it is
  # keyed on who they are (or their session), never on a post.
  def clear_random_trail
    skip_authorization
    trail = RandomTrail.for(CurrentUser.user, session, params[:q].to_s)
    trail.clear!
    render json: { cleared: trail.search, history: 0 }, status: :ok
  end

  # The creator lamps' re-read: which of the named artist tags are active
  # now (CreatorActivity). It counts only posts that exist for the caller
  # (nothing hidden from them, nothing safe mode withholds) and answers only
  # for artist tags. A signed-out caller is answered only for the creators the
  # front page features (MembersOnly.anonymous_featured_tags): the hero band
  # is the only page that draws lamps for them, and a lamp on any other name
  # would tell a visitor when a creator the operator did not choose to show
  # them last posted. Bounded: a hundred names a call, one range scan however
  # many are asked.
  def creator_activity
    skip_authorization
    names = params[:tags].to_s.split(",").map(&:strip).reject(&:blank?).first(CreatorActivity::MAX_NAMES)
    names &= MembersOnly.anonymous_featured_tags.to_a if MembersOnly.signed_out?(CurrentUser.user, request)
    render json: { active: CreatorActivity.active(names, viewer: CurrentUser.user), window: Danbooru.config.creator_active_window.to_i }, status: :ok
  end

  private

  # The comment section travels as rendered HTML rather than as data. It is
  # upstream's own component -- rebuilding comment markup client-side to avoid
  # one string would mean owning comment rendering, moderation affordances and
  # DText output forever, and they would drift.
  #
  # nil (rather than an empty string) when comments are off, so the client can
  # tell "no comments section" from "a section with nothing in it" and leave the
  # server-rendered markup alone.
  def comments_html(post)
    return nil unless Danbooru.config.comments_enabled?.to_s.truthy?

    # Partial lookup follows the REQUEST's format, and this request is JSON --
    # so the comment form partial resolves to a JSON template that does not
    # exist and the whole response 406s. The form only renders for a viewer who
    # may comment, which is why this failed for logged-in users and nobody else:
    # every signed-in reader's client-side navigation would have fallen back to
    # a full page reload.
    #
    # Restored rather than left set: nothing after this renders a template, but
    # a controller that quietly changes its own view lookup for the rest of the
    # action is a trap for the next thing added here.
    previous = lookup_context.formats
    lookup_context.formats = [:html]
    view_context.render(CommentSectionComponent.new(post: post, current_user: CurrentUser.user))
  ensure
    lookup_context.formats = previous if previous
  end
end
