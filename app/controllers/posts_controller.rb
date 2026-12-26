# frozen_string_literal: true

class PostsController < ApplicationController
  respond_to :html, :xml, :json, :js
  layout "sidebar"

  before_action :log_search_query, only: :index
  # Not for a gallery window chunk: the page it extends logged its search.
  after_action :log_search_count, only: :index, if: -> { request.format.html? && response.successful? && !request.variant.window? }

  def index
    refuse_window_chunk! if request.variant.window?
    reader = MediaDoorAsk.matrix_reader(request, params)

    if reader
      # fourier-auth's in-room ask: which of these posts the reader may not
      # see (MediaDoorAsk.hidden_from_reader), not a search.
      authorize Post
      render json: MediaDoorAsk.hidden_from_reader(params[:tags], reader)
    elsif params[:md5].present?
      @post = authorize Post.find_by!(md5: params[:md5])
      # Same rule by the other door: an md5 lookup must not confirm a gated post
      # exists when the post page would not.
      # One rule, Post#hidden_from?: gated, deleted or jailed, under a hidden creator prefix, hidden by its creator.
      raise ActiveRecord::RecordNotFound if @post.hidden_from?(CurrentUser.user)
      raise ActiveRecord::RecordNotFound if @post.safeblocked?
      respond_with(@post) do |format|
        format.html { redirect_to(@post) }
      end
    elsif params[:random].to_s.truthy?
      # post_query, NOT normalized_query. The normalized one carries the implicit
      # metatags, and stringifying it into a redirect publishes them: a signed-out
      # visitor clicking "Random" got the whole gated tag list in their URL bar,
      # and then blew their own tag limit on the request that followed.
      #
      # Nothing is lost by dropping them here. The redirect target rebuilds a
      # PostSet, which applies the implicit metatags again -- so the random pick
      # is still made over the filtered set.
      query = "#{post_set.post_query} random:#{post_set.per_page}".strip
      authorize Post
      redirect_to posts_path(tags: query, page: params[:page], limit: params[:limit], format: request.format.symbol)
    else
      @posts = authorize post_set.posts, policy_class: PostPolicy
      # Fork: what the gallery showed a signed-out viewer is what their post
      # pages may open (MembersOnly.anonymous_shown_post). The html gallery
      # only -- the newest posts, or a featured creator's page: an md5 ask
      # (fourier-auth's, json) names a file the caller already had, and must
      # not turn into a post page for whoever asked.
      MembersOnly.remember_shown_to_anonymous(@posts.map(&:id), safe_mode: CurrentUser.safe_mode?) if anonymous_gated? && request.format.html?
      # The signed-out md5 ask answers only posts the site has shown signed
      # out (MembersOnly.anonymous_md5_rows); every other md5 is absent.
      @posts = MembersOnly.anonymous_md5_rows(@posts) if anonymous_gated? && request.format.json? && post_set.tag_string.present?
      # Which asked holds: value each post answered (HoldsMatch): a batched
      # pre-upload check maps its hits back to files in one search.
      HoldsMatch.annotate(@posts, post_set.post_query) if request.format.json? || request.format.xml?
      @preview_size = params[:size].presence || cookies[:post_preview_size].presence || PostGalleryComponent::DEFAULT_SIZE
      raise PageRemovedError if request.format.html? && post_set.banned_artist?

      respond_with(@posts) do |format|
        format.atom
        # The gallery window's chunk: the cards alone (posts/index.html+window).
        format.html.window { render layout: false }
      end
    end
  end

  def show
    @post = authorize Post.eager_load(:uploader, :media_asset).find(params[:id])
    # Gated content does not exist for a viewer without sees_restricted_posts (gate 1, unless they
    # uploaded it or its creator let them in), including by direct
    # link. RecordNotFound rather than a 403: telling someone "there is something
    # here you may not see" is itself a disclosure, and for the tags on this list
    # it is the one kind of disclosure most worth not making. A 404 says only
    # what a 404 says.
    # A deleted post answers nothing, by any door. Same 404 rather than a 403,
    # for the same reason: "there is something here you may not see" is itself
    # the disclosure, and troll jail exists so that there is nothing to point at.
    # One rule, Post#hidden_from?: gated, deleted or jailed, under a hidden creator prefix, hidden by its creator.
    raise ActiveRecord::RecordNotFound if @post.hidden_from?(CurrentUser.user)
    # Safe mode withholds the post itself, not only its image: for the
    # viewers it covers a questionable or explicit post is absent, as if
    # hidden (CONTENT_GATING.md 10), so its page, JSON and tags answer
    # nothing. Same 404, by every door that opens one post.
    raise ActiveRecord::RecordNotFound if @post.safeblocked?
    raise PageRemovedError if request.format.html? && !request.variant.tooltip? && @post.banblocked?(CurrentUser.user)

    # CREATOR_VISIBILITY Q2 (ruled 2026-10-07): "admins only may view a post
    # its creator hid; every such view is logged." The page view only -- not
    # a hover tooltip, the JSON, a listing or a media fetch, which are not an
    # admin choosing to open the post. Admin-only, like the panel's own log.
    CreatorVisibility.log_admin_view(@post, CurrentUser.user) if request.format.html? && !request.variant.tooltip?

    if request.format.html?
      # The relationship notices name their posts -- "has 2 children", a
      # link to parent:<id> -- so they are built from the posts that exist
      # for this viewer, not from every row (Post#relatives_shown_to, which
      # the Modulation payload reads too). Review, 2026-10-08.
      relatives = @post.relatives_shown_to(CurrentUser.user)
      @parent_post, @sibling_posts, @child_posts = relatives.values_at(:parent, :siblings, :children)
    end

    respond_with(@post) do |format|
      format.html.tooltip { render layout: false }
    end
  end

  # The historical navbar's prev/next: one hop through the search, by the one
  # walker (PostNeighbors), so it follows the search's order; the browsing
  # tier refuses it below full browsing (410).
  def show_seq
    authorize Post
    post = Post.find(params.expect(:id))
    raise ActiveRecord::RecordNotFound if post.hidden_from?(CurrentUser.user) || post.safeblocked?

    direction = (params[:seq] == "prev") ? :prev : :next
    found = PostNeighbors.new(post: post, tags: params[:q].presence || params[:tags]).run(direction, 1)[:ids].first
    redirect_to(post_path(found || post.id, q: params[:q]))
  end

  def create
    @upload_media_asset = UploadMediaAsset.find(params[:upload_media_asset_id])
    @post = authorize Post.new_from_upload(@upload_media_asset, **permitted_attributes(Post).to_h.symbolize_keys)
    @post.save_if_unique(:md5)

    if @post.errors.none?
      notice = @post.warnings.full_messages.join(".\n \n") if @post.warnings.any?
      # Fork: the post page answers not found to this uploader when safe mode
      # hides the post (#show), so an HTML upload goes back to the upload page
      # and says where it went. JSON callers get the post as before.
      if request.format.html? && @post.safeblocked?
        hidden = "Uploaded as post ##{@post.id}. Safe mode hides it from you because it is rated #{@post.pretty_rating}."
        redirect_to new_upload_path, notice: [hidden, notice].compact.join("\n \n")
      else
        respond_with(@post, notice: notice)
      end
    elsif @post.errors.of_kind?(:md5, :taken)
      @original_post = Post.find_by!(md5: @post.md5)
      # Fork: a post this uploader may not see is neither changed nor named
      # (Post#refuses_duplicate_upload_from?).
      return refuse_unpostable_file if @original_post.refuses_duplicate_upload_from?(CurrentUser.user)

      # Don't let users edit posts they can't see, so they can't make them visible by removing restricted tags or changing the rating.
      if policy(@original_post).update?
        # The merge is a post save, which may refuse (a tag only the jail
        # adds, R2; a locked tag): say so rather than claim the merge.
        if @original_post.update(rating: @post.rating.presence || @original_post.rating, parent_id: @post.parent_id || @original_post.parent_id, tag_string: "#{@original_post.tag_string} #{params.dig(:post, :tag_string)}")
          flash[:notice] = "Duplicate of post ##{@original_post.id}; merging tags"
        else
          flash[:notice] = "Duplicate of post ##{@original_post.id}; tags not merged: #{@original_post.errors.full_messages.join("; ")}"
        end
      else
        flash[:notice] = "Duplicate of post ##{@original_post.id}"
      end

      redirect_to @original_post
    else
      @post.tag_string = params.dig(:post, :tag_string) # Preserve original tag string on validation error
      respond_with(@post, render: { template: "upload_media_assets/show" })
    end
  end

  def update
    @post = authorize Post.find_writable!(params[:id])
    # Under the post's row lock, which reloads it (boo.122 D3, 2026-11-20).
    # The edit is merged into the post as read (old_tag_string, the three-way
    # merge in Post#merge_old_changes) and saved whole, so two writers that
    # each read it before the other saved left only the later one's tags.
    # sampling's tag push and its jail run 250 ms apart as one account, and
    # 429 production posts the jail deleted carry no troll_jail (counted
    # 2026-11-20; how each lost it was not traced). Locked, the second writer
    # reads the first one's save. Writable is asked again of the copy the lock read: a
    # post jailed or deleted in between is not written either (R1).
    @post.with_lock do
      raise ActiveRecord::RecordNotFound unless @post.writable_by?(CurrentUser.user)

      @post.update(permitted_attributes(@post))
    end
    @show_votes = (params[:show_votes].presence || cookies[:post_preview_show_votes].presence || "false").truthy?
    @preview_size = params[:size].presence || cookies[:post_preview_size].presence || PostGalleryComponent::DEFAULT_SIZE
    respond_with_post_after_update(@post)
  end

  def destroy
    # find_writable!: a post hidden from the deleter is not found -- this
    # answers with the whole post (R1, operator 2026-11-20).
    @post = authorize Post.find_writable!(params[:id])

    if params[:commit] == "Delete"
      move_favorites = params.dig(:post, :move_favorites).to_s.truthy?
      @post.delete!(params.dig(:post, :reason), move_favorites: move_favorites, user: CurrentUser.user)
      flash[:notice] = "Post deleted"
    end

    respond_with_post_after_update(@post)
  end

  def revert
    @post = authorize Post.find_writable!(params[:id])
    @version = @post.versions.find(params[:version_id])
    @post.revert_to!(@version)

    respond_with(@post) do |format|
      format.js
    end
  end

  def copy_notes
    @post = Post.find_writable!(params[:id])
    @other_post = authorize Post.find_writable!(params[:other_post_id].to_i)
    @post.copy_notes_to(@other_post)

    if @post.errors.any?
      @error_message = @post.errors.full_messages.join("; ")
      render json: { success: false, reason: @error_message }.to_json, status: 400
    else
      head 204
    end
  end

  def random
    @post = Post.user_tag_match(params[:tags]).random(1).take
    authorize @post, policy_class: PostPolicy

    raise ActiveRecord::RecordNotFound if @post.nil?
    respond_with(@post) do |format|
      format.html { redirect_to post_path(@post, q: params[:tags]) }
    end
  end

  def mark_as_translated
    @post = authorize Post.find_writable!(params[:id])
    @post.mark_as_translated(params[:post])
    respond_with_post_after_update(@post)
  end

  private

  # The answer to an upload whose file is held by a post the uploader may not
  # see (Post#refuses_duplicate_upload_from?). It names no post: no id in the
  # body, no Location, no "Duplicate of post #N" notice -- upstream's answer
  # was a 302 to that post, which handed its id to whoever uploaded the
  # bytes. `reason` is the machine-readable word a client branches on, in the
  # shape the fork's other refusals use ({ error, fix, reason }); `success`
  # and `message` are upstream's error-page keys. It says only that THIS FILE
  # will not be posted, which is all an uploader can be told: the refusal
  # itself is unavoidable, the post behind it is not.
  UNPOSTABLE_REASON = "unpostable"
  UNPOSTABLE_ERROR = "This file cannot be posted."
  UNPOSTABLE_FIX = "Do not retry: this file will not be posted. Upload a different file."

  def refuse_unpostable_file
    @post.errors.clear
    @post.errors.add(:base, UNPOSTABLE_ERROR)
    @post.tag_string = params.dig(:post, :tag_string)
    body = { success: false, error: UNPOSTABLE_ERROR, message: UNPOSTABLE_ERROR, fix: UNPOSTABLE_FIX, reason: UNPOSTABLE_REASON }

    respond_to do |format|
      format.html do
        flash.now[:notice] = UNPOSTABLE_ERROR
        render "upload_media_assets/show", status: 422
      end
      format.json { render json: body, status: 422 }
      format.xml { render xml: body.to_xml(root: "result"), status: 422 }
    end
  end

  # Is this request a signed-out viewer under the default-deny rule?
  def anonymous_gated?
    MembersOnly.default_deny? && MembersOnly.signed_out?(CurrentUser.user, request)
  end

  def post_set
    @post_set ||= begin
      tag_query = params[:tags] || params.dig(:post, :tags)
      tag_query = apply_modulation_panel_memory(tag_query)
      show_votes = (params[:show_votes].presence || cookies[:post_preview_show_votes].presence || "false").truthy?
      cursors = { anchor: params[:anchor].presence&.to_s, before: params[:before].presence&.to_s }
      # The HTML listing reads newest by the original date; the API and the
      # feeds keep id order, which their clients page by (PostQuery#default_order).
      default_order = PostQuery::LISTING_DEFAULT_ORDER if request.format.html?
      PostSets::Post.new(tag_query, params[:page], params[:limit], format: request.format.symbol, show_votes: show_votes, window: gallery_window, default_order: default_order, **cursors)
    end
  end

  # The Modulation gallery is a window over its search (GALLERY_WINDOW.md
  # section 2): :page for the page it draws, :chunk for a run its script
  # fetches. HTML, and an interface with a windowed gallery only -- the API,
  # the feeds and classic's page keep their numbered pages untouched -- and
  # not the Random button,
  # which redirects to a random:N search the size of an ordinary page.
  def gallery_window
    return nil unless request.format.html? && current_interface.capable?("windowed_gallery") && action_name == "index" && params[:random].blank?

    request.variant.window? ? :chunk : :page
  end

  # A chunk is the Modulation gallery's, for a viewer who may browse: below
  # the browsing tier the gallery is one page with nothing to fetch, so the
  # window is never drawn for them (PostSets::Post#windowing?) and a chunk
  # is refused by name. A chunk's cursor is refused by paginate, as any
  # cursor is; this is the window's own decision, for the head chunk.
  def refuse_window_chunk!
    raise PostQuery::Error, "variant=window is the Modulation gallery's chunk of a search. Fix: add preset=modulation." unless current_interface.capable?("windowed_gallery")
    return if CurrentUser.user.can_browse_freely?

    raise PaginationExtension::PaginationError, "The gallery window is for full accounts: this account sees one page of results. Fix: open the search without variant=window."
  end

  # fourier: the Modulation search panel retains its settings server-side and
  # does not reset between searches (operator ruling 2026-09-04). An explicit
  # order: in the query IS the panel being set, so it is recorded; a query
  # without one gets the remembered sort re-applied. sort_reset clears the
  # memory (the blank select option). Deleted posts are NOT remembered here --
  # they are asked for in the search. HTML, and an interface whose gallery
  # remembers its sort only: the API sees exactly what it asked. A memory
  # that cannot be read or written fails the page, logged by
  # render_error_page: the plain search in its place would be a gallery
  # sorted other than the viewer asked, with nothing said.
  def apply_modulation_panel_memory(tag_query)
    return tag_query unless request.format.html? && current_interface.capable?("remembers_gallery_sort") && action_name == "index" && params[:random].blank?
    # A gallery window chunk carries its page's search whole, the remembered
    # sort already in it: re-reading the memory here would let another tab's
    # change of sort reorder the run mid-walk, and record! on every chunk.
    return tag_query if request.variant.window?
    # A signed-out viewer's gallery is the newest posts and nothing else
    # (MembersOnly.anonymous_post_listing): a sort remembered in their session
    # would be a query by another name.
    return tag_query if anonymous_gated?

    ModulationSetting.record!(CurrentUser.user, session, { "gallery_sort" => "" }) if params[:sort_reset].present?

    query = tag_query.to_s
    settings = ModulationSetting.for_viewer(CurrentUser.user, session)
    explicit_order = query[/\border:(\S+)/i, 1]

    if params[:sort_reset].blank?
      if explicit_order.present?
        ModulationSetting.record!(CurrentUser.user, session, { "gallery_sort" => explicit_order }) if explicit_order != settings["gallery_sort"]
      elsif settings["gallery_sort"].present?
        query = [query.presence, "order:#{settings['gallery_sort']}"].compact.join(" ")
      end
    end

    # Deleted posts are A SEARCH now, not remembered state (operator ruling
    # 2026-09-07): you ask for them with `status:deleted` or `status:any` like
    # any other term. The panel used to remember a toggle and widen a
    # status-less query on your behalf, which meant a search could quietly
    # return something other than what it said. The stored column is left
    # alone and simply no longer read.

    query.presence
  end

  def log_search_query
    DanbooruLogger.add_attributes("search", {
      query: post_set.normalized_query.to_s,
      page: post_set.current_page,
      limit: post_set.per_page,
      tag_count: post_set.post_query.tag_names.length,
      metatag_count: post_set.post_query.metatags.length,
      anchor: post_set.anchor,
      before: post_set.before,
      variant: request.variant.first&.to_s,
    }.compact)
  end

  def log_search_count
    DanbooruLogger.add_attributes("search", { count: post_set.post_count })
  end

  def respond_with_post_after_update(post)
    respond_with(post) do |format|
      format.html do
        if post.warnings.any?
          flash[:notice] = post.warnings.full_messages.join(".\n \n").truncate(500)
        end

        if post.errors.any?
          flash[:notice] = post.errors.full_messages.join("; ").truncate(500)
        end

        redirect_to post_path(post, { q: params[:q] }.compact_blank)
      end

      # A refused save answers 422 with why (R2, 2026-11-20): it answered 200
      # with the unsaved post, and sampling's client read that as written.
      format.json do
        if post.errors.any?
          render json: { success: false, message: post.errors.full_messages.join("; "), errors: post.errors.full_messages }, status: 422
        else
          render json: post.to_json
        end
      end
    end
  end
end
