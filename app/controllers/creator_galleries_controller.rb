# frozen_string_literal: true

# Creator Gallery: a user's individualized presentation page. Reads are public;
# ALL writes are gated to the page's Matrix identity (via FourierIdentity) or an
# admin. A non-admin can only ever create/edit the page matching their own
# verified MXID.
#
# WHOSE ACCOUNT IT IS (design CREATOR_VISIBILITY section 9, ruled 2026-10-07).
# user_id is the only stored link from a Matrix identity to a booru account,
# and CreatorControl reads it: whoever it names controls the creator's posts.
# So it is set only under BOTH sessions at once -- the verified identity
# matching the page and a signed-in, unbanned booru account -- at creation, or
# later by linking. An admin may make or edit a page; an admin is never
# recorded as its account, and nobody re-links a page already linked. An
# admin may UNLINK one (logged, admin-only), which is how a page made before
# this rule, carrying the admin's own id, is put right.
#
# CLAIMS. Filing an ArtistClaim on a creator tag for the page's linked account
# is that account's act alone, under that verified identity: the claim is the
# creator's word. Who decides it (operator, 2026-11-05): a direct match of
# the page's Matrix name is approved as it is filed; every other name goes to
# an admin (Admin::ArtistClaimsController) in one CreatorClaimRequest with the
# creator's note. The same account files and releases a claim on an original
# character, <name>_(<qualifier>) (CharacterClaim): the qualifier is the
# page's slug or a creator name it holds, and the claim is approved on filing.
#
# ONE ROUTE. Linking, unlinking and filing a claim are explicit acts on the
# gallery, so they ride its own update route (PATCH creators/:slug with
# link_account, unlink_account, claim_tag, claim_character or
# release_character) rather than new routes (operator ruling 2026-09-24: "do
# not build new routes, reuse existing routes").
#
# THE PANEL (CREATOR_VISIBILITY sections 4-5 and Q5; built 2026-10-09). Who
# sees a creator's posts is set on this page's edit screen and written through
# PATCH creators/:slug with panel=<act>, one act from a closed list (routes
# ruling 2026-09-24: no new routes). Writing needs what claims and linking
# need -- the verified identity AND the page's linked booru account, signed
# in and unbanned -- or an admin, whose every write the models log where
# only admins read. Moderators never reach it (Q2). Each write runs under
# the gallery's row lock and asks again on the reloaded row, so an unlink or
# a ban that landed after the page loaded refuses it; every id is resolved
# through this gallery, so a hand-made form cannot reach another creator's
# rows, and a refusal never says whether such a row exists.
#
# JOIN REQUESTS (Q5) ride the same PATCH from a VISITOR (join_group,
# join_withdraw): one of the two writes here that are not the owner's. `join_request?`
# is the single predicate both the owner gate's exemption and update's
# first-line dispatch read, so the two cannot disagree and a join PATCH can
# never reach a link, a claim, the panel or the settings. The other is a
# held gallery's CLAIM CODE (redeem_claim_code; gallery gift #1389), read by
# claim_redemption? the same way.
#
# THE IDENTITY HEADER IS A BROWSER COOKIE. fourier-auth turns the visitor's
# fourier_session cookie (SameSite=lax, sent from every 41chan.net subdomain)
# into X-Fourier-Identity, and ApplicationController skips CSRF protection for
# an API-key request. Honouring both on one request would let a page on any
# subdomain act as the visitor's Matrix identity under the API key's booru
# account. So the header counts only on a request carrying the booru's own
# session (owner_identity?).
class CreatorGalleriesController < ApplicationController
  layout "sidebar"

  before_action :load_gallery, only: %i[show edit update add_post remove_post create_message destroy_message]
  # A visitor's join request is the only write a non-owner makes here; the
  # same join_request? decides update's first line (2026-10-09).
  before_action :require_owner!, only: %i[edit update add_post remove_post create_message destroy_message], unless: :visitor_write?

  # The panel's acts (PATCH creators/:slug, panel=<act>), each with the block
  # of the panel it answers on -- :group for an act on one group, which
  # comes back with that group open (open_group, by URL only: the panel
  # remembers the creator's place for the next page and nothing more).
  # Anything else is a 400.
  PANEL_ACTS = {
    "default_audience" => "creator-panel-default",
    "post_audience" => "creator-panel-posts",
    "make_group" => "creator-panel-groups",
    "group_requests" => :group,
    "dissolve_group" => "creator-panel-groups",
    "add_member" => :group,
    "remove_member" => :group,
    "set_rule" => "creator-panel-people",
    "clear_rule" => "creator-panel-people",
    "approve_request" => "creator-panel-requests",
    "refuse_request" => "creator-panel-requests",
  }.freeze

  # The page fields an update can change, as the canary says them
  # (CreatorCanaryAlert); page_private is said on its own.
  PAGE_FIELD_WORDS = { "title" => "its title", "bio" => "its bio", "matrix_contact" => "its contact", "show_contact" => "whether it shows its contact" }.freeze

  # A panel write refused before it reached a model, with the words to show.
  class Refused < StandardError; end

  NOT_YOUR_POST = "Post #%s is not one of your posts (or does not exist): only posts you sent from Matrix, or that carry " \
                  "a creator tag you have an approved claim on, are yours to set."
  NOT_TAKING_REQUESTS = "That group is not taking requests. The creator decides which groups people can ask to join."
  # Q8: a block beats membership, so letting a blocked person into a group
  # opens nothing, and the notice says so (repair, 2026-10-09).
  BLOCK_BEATS_MEMBERSHIP = "you keep them out of all your posts, and a block beats membership: remove it under People you let in or keep out to let them see."
  # Why a post's ticked groups were dropped, per audience: Everyone lists
  # groups too (the widening past the level gate), so "only Members of my
  # groups lists groups" would be false.
  GROUPS_NOT_KEPT = {
    "private" => "Groups never open a private post, so the ticked groups were not kept.",
    "inherit" => "It now follows your default, which has its own groups; the ticked groups were not kept.",
  }.freeze

  # A list, so at most the viewer's page (User#listing_per_page_limit;
  # ACCOUNT_LIMITS.md 2.4): 60 for a full account, one page below.
  #
  # A held gallery is listed to the Owner alone (load_gallery). A private
  # page this viewer is not let in to, whose address is a creator tag hidden
  # from them (CreatorPrefixes.hidden_for?), is left out: its address alone
  # would name the tag.
  def index
    skip_authorization
    viewer = CurrentUser.user
    galleries = CreatorGallery.order(updated_at: :desc).limit([60, viewer.listing_per_page_limit].min)
    galleries = galleries.where(held_since: nil) unless viewer.is_owner?
    @galleries = galleries.reject { |g| !g.page_open_to?(viewer, request) && CreatorPrefixes.hidden_for?(g.slug, viewer) }
  end

  # The visitor's own standing with this creator's groups, and nothing else:
  # the groups open to requests, the viewer's own memberships and their latest
  # request per group (CREATOR_VISIBILITY Q5; the creator panel, 2026-10-09).
  # Nobody else's name, no counts. A closed group is listed only to a viewer
  # with something of their own in it -- a current membership, a request
  # still waiting (which they may withdraw), or a refusal still standing --
  # so closing a group never hides a viewer's own request from them.
  #
  # The page itself is the creator's layout as this viewer may see it
  # (CreatorGalleryLayout#draw), drawn before any of that.
  #
  # A private page this viewer is not let in to (CreatorGallery#page_open_to?)
  # is its banner and avatar and nothing else, cut here before anything
  # renders or is granted: no band, no News, no join section.
  #
  # A page that is not private, opened by anyone, first records the posts
  # its creator placed on it, which lets them through Gate 3 for every viewer
  # while fresh (operator, 2026-11-01: "not scoped to any given user";
  # MembersOnly.remember_placed) -- before the draw, so the draw draws them.
  # A private page records nothing, even for a viewer it is open to.
  def show
    skip_authorization
    viewer = CurrentUser.user
    @layout = CreatorGalleryLayout.new(@gallery)
    MembersOnly.remember_placed(@layout.placed_post_ids) unless @gallery.page_private?
    @draw = @layout.draw(viewer, manager: owner_identity? || viewer.is_admin?)
    @avatar = @layout.avatar(viewer)
    @closed = !@gallery.page_open_to?(viewer, request)
    @draw = { banner: @draw[:banner], hero: { tags: [], slides: [] }, minis: [], locked_count: 0, owner_notices: [], tuner: CreatorGalleryLayout::DEFAULTS["tuner"], harmonics: [] } if @closed
    grant_anonymous_draw if MembersOnly.default_deny? && MembersOnly.signed_out?(viewer, request)
    return if @closed
    return if viewer.is_anonymous? || viewer.is_banned? || viewer.id == @gallery.user_id
    return if CreatorUserRule.exists?(creator_gallery: @gallery, user: viewer, post_id: nil, rule: CreatorUserRule::BLOCK)

    groups = @gallery.creator_groups
    @join_memberships = CreatorGroupMembership.where(user: viewer, creator_group_id: groups.select(:id)).index_by(&:creator_group_id)
    @join_requests = CreatorJoinRequest.where(user: viewer, creator_group_id: groups.select(:id)).order(:created_at, :id).index_by(&:creator_group_id)
    standing = @join_requests.values.select { |asked| asked.pending? || asked.refusal_standing? }.map(&:creator_group_id)
    mine = @join_memberships.values.select(&:active?).map(&:creator_group_id) + standing
    @join_groups = groups.where(open_to_requests: true).or(groups.where(id: mine)).order(Arel.sql("tier ASC NULLS LAST"), :name).to_a
  end

  # The creation screen draws the page under the name it will have: the
  # verified identity's localpart, or none for staff without one.
  def new
    skip_authorization
    @identity = api_request? ? nil : FourierIdentity.current(request)
    @gallery = CreatorGallery.new(slug: slug_from(@identity))
  end

  # The page in edit mode: the same layout, drawn as the curator sees it, with
  # the tags the bands may use. As json (edit.json?tags=a+b, the same route),
  # the posts a band with those tags may choose from.
  #
  # With view=identity, the creator's Identity dashboard instead (identity).
  def edit
    skip_authorization
    log_editor_open unless request.format.json?
    return identity if params[:view] == "identity" && !request.format.json?

    @layout = CreatorGalleryLayout.new(@gallery)
    return render(json: as_curator { |viewer| @layout.candidates(params[:tags].to_s.split, viewer) }) if request.format.json?

    @viewer, @draw, @palette, @avatar = as_curator do |viewer|
      [viewer, @layout.draw(viewer, manager: true, fill: false), @layout.palette(viewer), @layout.avatar(viewer)]
    end
    @timed_links, @timed_links_problem = timed_links_listing
  end

  # Claim your page. A non-admin may only create the gallery for their own
  # verified identity; an admin may pass an explicit matrix_id. The Owner may
  # instead pass a held_tag, for a held gallery (create_held).
  #
  # The account recorded is the one signed in UNDER that verified identity.
  # An admin making a page for someone else's MXID is not that person, so
  # the page starts unlinked and its owner links it (link_account).
  def create
    skip_authorization
    return create_held if params.dig(:creator_gallery, :held_tag).present?

    verified = @identity = api_request? ? nil : FourierIdentity.current(request)
    # A Matrix ID an admin typed wins over the admin's own identity: the
    # staff strip is how a page is made for someone else.
    typed = CurrentUser.user.is_admin? ? params.dig(:creator_gallery, :matrix_id).to_s.strip : ""
    mxid = typed.presence || verified
    raise User::PrivilegeError, "Sign in with your Matrix identity to create a page." if mxid.blank?

    own = verified.present? && mxid.casecmp?(verified)
    @gallery = CreatorGallery.new(gallery_params)
    @gallery.assign_attributes(matrix_id: mxid, slug: slug_from(mxid), user_id: own ? CurrentUser.user.id : nil)
    CreatorGalleryPreset.default&.apply_to(@gallery)
    if @gallery.save
      # Straight to the creator's names, where the creator-name tour starts.
      # An account signed in under the identity is linked by the create
      # itself, so step 2 is already done for it.
      if @gallery.user_id
        notice = "Page created, and your booru account is linked. Next is step 3: claim your names."
      else
        notice = "Page created. Next is step 2: link the booru account, so step 3 can find its posts."
      end
      redirect_to edit_creator_gallery_path(@gallery, view: "identity"), notice: notice
    else
      render :new, status: 422
    end
  end

  def update
    skip_authorization
    # FIRST, and returning: require_owner! was skipped for exactly this
    # (join_request?, 2026-10-09), so nothing below may run for it.
    return file_join_request if join_request?
    return redeem_claim_code if claim_redemption?
    return send_test_alert if params[:canary_test].present?
    return issue_claim_code if params[:issue_claim_code].present?
    return look_preset_write if params[:look_preset].present?
    return link_account if params[:link_account].present?
    return unlink_account if params[:unlink_account].present?
    return hide_harmonic(params[:harmonic_hide], hide: true) if params[:harmonic_hide].present?
    return hide_harmonic(params[:harmonic_unhide], hide: false) if params[:harmonic_unhide].present?
    return file_claim(params[:claim_tag]) if params.key?(:claim_tag)
    return file_character_claim(params[:claim_character]) if params.key?(:claim_character)
    return take_up_character(params[:take_up_character]) if params[:take_up_character].present?
    return release_character_claim(params[:release_character]) if params[:release_character].present?
    return panel_write if params[:panel].present?
    return timed_link_write if params[:timed_link].present?
    return save_layout if params[:layout].present?

    if @gallery.update(gallery_params)
      changed = @gallery.saved_changes.keys
      fields = changed.filter_map { |field| PAGE_FIELD_WORDS[field] }
      privacy = @gallery.page_private ? "made it private" : "opened it to everyone"
      words = [("changed #{fields.to_sentence}" if fields.any?), (privacy if changed.include?("page_private"))].compact
      log_change(words.join(" and ")) if words.any?
      return redirect_to(creator_gallery_path(@gallery))
    end

    # The page fields alone (an API client; the editor saves them with the
    # layout): the problems, each naming itself, on the edit page or as JSON.
    respond_to do |format|
      format.html { redirect_to edit_creator_gallery_path(@gallery), notice: @gallery.errors.full_messages.join("; ") }
      format.json { render json: { ok: false, problems: @gallery.errors.full_messages }, status: 422 }
    end
  end

  # --- the bands' posts, one at a time (the API's door; the editor saves the
  # whole layout through update) ---
  def add_post
    skip_authorization
    # A post hidden from the curator is "not found" (Post.find_visible!).
    problem = as_curator do |viewer|
      post = Post.find_visible!(params.expect(:post_id))
      CreatorGalleryLayout.new(@gallery).add(post, params[:band].presence || "hero", viewer)
    end
    if problem.nil?
      log_change("added post ##{params[:post_id].to_i} to it")
      return respond_change
    end

    respond_to do |format|
      format.html { redirect_to edit_creator_gallery_path(@gallery), notice: problem }
      format.json { render json: { ok: false, problems: [problem] }, status: 422 }
    end
  end

  # Off the band named (band=hero, mini1, ...), or off every band when none is.
  def remove_post
    skip_authorization
    rows = @gallery.creator_gallery_posts.where(post_id: params[:post_id])
    rows = rows.where(band: params[:band]) if params[:band].present?
    log_change("removed post ##{params[:post_id].to_i} from it") if rows.destroy_all.any?
    respond_change
  end

  # --- blog messages ---
  def create_message
    skip_authorization
    message = @gallery.creator_gallery_messages.create(body: params.expect(creator_gallery_message: [:body])[:body])
    log_change("posted a message on it") if message.persisted?
    respond_change
  end

  def destroy_message
    skip_authorization
    log_change("deleted a message from it") if @gallery.creator_gallery_messages.where(id: params[:message_id]).destroy_all.any?
    respond_change
  end

  # Timed links (below): where the editor scrolls back to, and what a creator
  # reads when the link service fails (the log carries the reason).
  TIMED_LINKS_ANCHOR = "modcreator-box-timed-links"
  TIMED_LINK_FAILED = "Not done: the link service did not answer as it should. The server log says what is wrong; the site owner fixes it, then try again."

  private

  # THE IDENTITY DASHBOARD (edit?view=identity; operator, 2026-11-05): the
  # creator's names, their original characters and who sees their posts, in
  # one place. The Claim Pool starts with the page's direct-name
  # counterparts, adds what the creator searched for (creator_q) and any name
  # a link brought (pool[]), each labelled by what filing it would do
  # (CreatorClaimRequest.pool). With fragment=pool, only the rows the search
  # found, for the page's script to add to the pool it shows. With popout=1,
  # the page alone, for a window of its own.
  #
  # Read-only to anyone but the claimant: the verified owner signed in as the
  # page's linked, unbanned account.
  def identity
    user = CurrentUser.user
    @signed_in_owner = owner_signed_in?
    @claimant = @signed_in_owner && @gallery.user_id == user.id
    @panel_refusal = panel_refusal
    @claims = @gallery.artist_claims.order(created_at: :desc, id: :desc)
    @character_claims = @gallery.character_claims.order(created_at: :desc, id: :desc)
    @tours = ModulationSetting.for_viewer(user, session)["tours"].to_h
    @creator_q = params[:creator_q].to_s.strip
    @asked = Array(params[:pool]).map { |name| Artist.normalize_name(name.to_s) }.compact_blank.first(CreatorClaimRequest::MAX_NAMES)
    @pool = @held_characters = @ready_characters = []
    @character_qualifiers = [@gallery.slug]
    if @claimant
      found = CreatorClaimRequest.search(user, @creator_q)
      return render(partial: "creator_galleries/pool_rows", locals: { rows: CreatorClaimRequest.pool(@gallery, user, found), asked: [] }) if params[:fragment] == "pool"

      @pool = CreatorClaimRequest.pool(@gallery, user, CreatorClaimRequest.counterparts(@gallery) + @asked + found)
      @held_characters = CharacterClaim.held_for(@gallery).order(:tag_name).to_a
      @ready_characters = CharacterClaim.ready_for(@gallery, user)
      @character_qualifiers = [@gallery.slug, *CharacterClaim.creator_names(@gallery.id)].uniq
    end
    render :identity, layout: popout? ? "popout" : "sidebar"
  rescue CreatorPrefixes::ConfigError => e
    # Fork: words only (BUR review 2026-10-19). What is wrong with the list
    # -- a path on the server, an errno, the fix's command -- goes to the
    # log, never onto the creator's page.
    Rails.logger.error("creator page @#{@gallery.slug}: Claim Pool not shown, the creator-prefix list is broken: #{e.message}")
    @pool = @held_characters = @ready_characters = []
    flash.now[:notice] = "Creator names cannot be claimed right now: the creator-prefix list is broken; the server log says what is wrong. The site owner fixes the list, then try again"
    render :identity, layout: popout? ? "popout" : "sidebar"
  end

  # The dashboard in a window of its own (its Pop out button) is drawn bare,
  # and every answer from it comes back bare.
  def popout? = params[:popout] == "1"
  helper_method :popout?

  # Where the dashboard is, as URL params: every write from it comes back
  # there, popped out or not.
  def identity_home = popout? ? { view: "identity", popout: "1" } : { view: "identity" }
  helper_method :identity_home

  def identity_path(**place) = edit_creator_gallery_path(@gallery, **identity_home, **place)

  # --- account link and creator claims (reached through update) ---

  # Link this page to the signed-in booru account of its verified owner. An
  # explicit act, never a side effect of visiting: it decides whose posts these
  # are. A page already linked stays as it is -- an admin unlinks it first.
  def link_account
    require_owner_signed_in!
    notice = @gallery.with_lock do
      if @gallery.user_id == CurrentUser.user.id
        "This page is already linked to your booru account."
      elsif @gallery.user_id.present?
        "This page is already linked to another booru account. Ask an admin to unlink it (an admin can, from " \
          "this page's edit screen), then link your own account here."
      else
        @gallery.update!(user_id: CurrentUser.user.id)
        "Linked to your booru account, #{CurrentUser.user.name}."
      end
    end
    redirect_to identity_path(anchor: "creator-account"), notice: notice
  end

  # Clear the page's booru account: an admin's correction, logged where only
  # admins read it, after which the verified owner links their own account.
  def unlink_account
    raise User::PrivilegeError, "Only an admin can unlink a creator page from its booru account." unless CurrentUser.user.is_admin?

    notice = @gallery.with_lock do
      linked = @gallery.user
      if linked.nil?
        "This page is not linked to a booru account."
      else
        @gallery.update!(user_id: nil)
        ModAction.log("unlinked the creator page #{@gallery.handle} from the booru account \"#{linked.name}\":#{Routes.user_path(linked)}",
                      :creator_gallery_unlink, subject: @gallery, user: CurrentUser.user)
        "Unlinked from #{linked.name}. The page's owner can now link their own account here."
      end
    end
    redirect_to identity_path(anchor: "creator-account"), notice: notice
  end

  # Hide one of this page's harmonics, or show it again: an admin's act
  # (CREATOR_TUNER.md sec 4.3, 4.5), under the gallery's lock and logged
  # inside it, as the unlink is. A hide puts the link on the removals list,
  # so no page may carry it, and the unhide takes it off -- unless another
  # page's copy is still hidden, which the removal then names. Both lock the
  # removal row, so two pages' hide and unhide cannot both miss the other's.
  # The owner's Save
  # never writes either (CreatorGalleryLayout#plan_harmonics). The log names
  # the page, not the harmonic: /mod_actions links every subject, and a
  # harmonic has no page of its own.
  def hide_harmonic(id, hide:)
    raise User::PrivilegeError, "Only an admin can hide or show a channel." unless CurrentUser.user.is_admin?

    notice = @gallery.with_lock do
      harmonic = @gallery.creator_gallery_harmonics.find_by(id: id)
      reason = params[:reason].to_s.strip
      if harmonic.nil?
        "This page has no channel #{id}. Reload the page and pick it again."
      elsif hide == harmonic.staff_hidden?
        hide ? "That channel is already hidden." : "That channel is not hidden."
      elsif hide
        harmonic.update!(staff_hidden_at: Time.zone.now, staff_hidden_by: CurrentUser.user, staff_hidden_reason: reason.presence)
        # Two pages hiding one link at once both find no row to lock; the
        # insert that loses the race takes the row that won.
        CreatorHarmonicRemoval.create_or_find_by!(url: harmonic.url.downcase) do |removal|
          removal.assign_attributes(removed_by: CurrentUser.user, reason: reason, source_harmonic_id: harmonic.id)
        end.lock!
        ModAction.log("hid the channel #{harmonic.url} on the creator page #{@gallery.handle}#{": #{reason}" if reason.present?}",
                      :creator_harmonic_hide, subject: @gallery, user: CurrentUser.user)
        "Hidden. #{harmonic.url} is on the removals list: no page can carry it until it is shown again."
      else
        harmonic.update!(staff_hidden_at: nil, staff_hidden_by: nil, staff_hidden_reason: nil)
        removal = CreatorHarmonicRemoval.lock.find_by(url: harmonic.url.downcase)
        still = CreatorGalleryHarmonic.where.not(staff_hidden_at: nil).where("lower(url) = ?", harmonic.url.downcase).order(:staff_hidden_at).first
        ModAction.log("showed the channel #{harmonic.url} on the creator page #{@gallery.handle} again", :creator_harmonic_unhide, subject: @gallery, user: CurrentUser.user)
        if still
          removal&.update!(source_harmonic_id: still.id)
          "Shown again. #{harmonic.url} stays on the removals list: another page's copy of it is still hidden."
        else
          removal&.destroy!
          "Shown again. #{harmonic.url} is off the removals list."
        end
      end
    end
    redirect_to edit_creator_gallery_path(@gallery), notice: notice
  end

  # The Claim Pool's one action: every ticked name (claim_tag[]) with the
  # creator's note, for this page's linked account (CreatorClaimRequest.file!,
  # which says what became of each). A direct match is theirs at once; the
  # rest go to an admin in one request.
  def file_claim(names)
    require_owner_signed_in!
    raise User::PrivilegeError, "Link this page to your booru account before claiming a creator tag." if @gallery.user_id != CurrentUser.user.id

    names = Array(names).compact_blank
    return redirect_to(identity_path(anchor: "creator-claims"), notice: "Nothing filed: tick at least one name in the Claim Pool, then send.") if names.empty?

    begin
      results = CreatorClaimRequest.file!(gallery: @gallery, user: CurrentUser.user, names: names, note: params[:claim_note].to_s)
    rescue CreatorClaimRequest::TooManyNames => e
      return redirect_to(identity_path(anchor: "creator-claims"), notice: "Nothing filed: #{e.message}.")
    end
    by = results.group_by(&:outcome)
    notice = [
      ("#{by[CreatorClaimRequest::IMMEDIATE].map(&:name).to_sentence} #{(by[CreatorClaimRequest::IMMEDIATE].size == 1) ? "is" : "are"} yours now." if by[CreatorClaimRequest::IMMEDIATE]),
      ("Asked for #{by[CreatorClaimRequest::REQUESTED].map(&:name).to_sentence}: an admin reviews the request, and the answer shows here." if by[CreatorClaimRequest::REQUESTED]),
      *Array(by[CreatorClaimRequest::REFUSED]).map { |result| "Not filed, #{result.name}: #{result.reason}." },
    ].compact.join(" ")
    redirect_to identity_path(anchor: "creator-claims"), notice: notice
  end

  # File a claim on an original character for this page's linked account:
  # CharacterClaim.prepare completes a bare name with the page's slug and
  # decides, and CharacterClaim#file! approves it at once. The tag is made at
  # approval, so a refused or waiting claim leaves none behind.
  #
  # character_qualifier: which of the creator's names goes in the brackets
  # of a bare name (the page's slug when absent).
  def file_character_claim(input)
    require_character_claimant!
    qualifier = params[:character_qualifier].to_s.strip
    input = "#{input.to_s.strip}_(#{qualifier})" if qualifier.present? && !input.to_s.strip.end_with?(")")
    claim, refusal = CharacterClaim.prepare(@gallery, CurrentUser.user, input)
    return redirect_to(characters_path, notice: "Not filed: #{refusal}") if refusal

    waits = claim.file!
    if waits.empty?
      redirect_to characters_path, notice: "Claim on #{claim.tag_name} approved: #{claim.tag_name} is yours now. Its wiki page is yours to write."
    else
      redirect_to characters_path, notice: "Claim on #{claim.tag_name} filed, and waits for an admin: #{waits.to_sentence}."
    end
  rescue ActiveRecord::RecordInvalid => e # a race with another filing, between the check and the save
    redirect_to characters_path, notice: "Not filed: #{e.record.errors.full_messages.join("; ")}"
  rescue ActiveRecord::RecordNotUnique
    redirect_to characters_path, notice: "Not filed: #{claim.tag_name} gained an approved claim meanwhile. Reload this page to see it."
  end

  # Give an original character up: the page's linked account, under the same
  # gate as filing. Only this page's approved claims are reachable.
  def release_character_claim(id)
    require_character_claimant!
    claim = @gallery.character_claims.approved.find_by(id: id)
    return redirect_to(characters_path, notice: "That is not one of this page's approved claims (it may already be released). Reload this page.") if claim.nil?

    claim.release!(by: CurrentUser.user)
    redirect_to characters_path, notice: "Released #{claim.tag_name}: its wiki page is open to everyone's edits again. The tag and its page stay."
  end

  # Take up a character held for one of this page's creator names ("reserved
  # for them", operator, 2026-11-05): CharacterClaim#take_up! approves it.
  def take_up_character(id)
    require_character_claimant!
    claim = CharacterClaim.held_for(@gallery).find_by(id: id)
    return redirect_to(characters_path, notice: "That character is not held for one of your names (it may already be taken up). Reload this page.") if claim.nil?

    claim.take_up!(@gallery, by: CurrentUser.user)
    redirect_to characters_path, notice: "#{claim.tag_name} is yours now. Its wiki page is yours to write."
  rescue ActiveRecord::RecordInvalid => e
    redirect_to characters_path, notice: "Not taken up: #{e.record.errors.full_messages.join("; ")}"
  end

  # Filing and releasing are the creator's acts alone: the verified identity,
  # signed in as the page's linked, unbanned booru account. No admin override.
  def require_character_claimant!
    require_owner_signed_in!
    return if @gallery.user_id == CurrentUser.user.id

    raise User::PrivilegeError, "Link this page to your booru account before claiming an original character: use \"Link this page " \
                                "to my booru account\" on this page, signed in to the booru as yourself."
  end

  def characters_path = identity_path(anchor: "creator-characters")

  # THE EDITOR'S SAVE (PATCH creators/:slug, JSON carrying `layout`): the
  # look, every band's posts and the Page fields at once, or nothing and
  # every problem, each naming its remedy (CreatorGalleryLayout#save).
  def save_layout
    look = params.expect(layout: [:headline, :subline, :layout, { banner: %i[post_id y], depth: %i[blur dim parallax],
                                                                  hero: [:effect, :dir, :hold, :cells, { tags: [], posts: [] }],
                                                                  minis: [[:tag, :effect, :dir, :hold, { posts: [] }]], tuner: %i[enabled placement],
                                                                  harmonics: [[:id, :shown, :url, :title, :subtitle, :cta, :background_post_id, :background_gradient,
                                                                               :focus_x, :focus_y, :zoom, :shade, { places: CreatorGalleryHarmonic::ELEMENTS.map(&:to_sym) }]],
                                                                  views: [%i[place post_id flip_h flip_v x y scale stretch]] }])
    problems = as_curator { |viewer| CreatorGalleryLayout.new(@gallery).save(page: gallery_params.to_h, look: look.to_h, viewer: viewer) }
    if problems.empty?
      log_change("saved the editor's layout, its bands and its page")
      render json: { ok: true, harmonic_ids: @gallery.creator_gallery_harmonics.reload.ids }
    else
      render json: { ok: false, problems: problems }, status: 422
    end
  end

  # THE ANONYMOUS GRANT (Creator Gallery rebuild, 2026-10-23). A signed-out
  # viewer may open any creator's page, promoted or not (operator,
  # 2026-10-23), and from it exactly the posts this page drew for them: recorded as the front page records its own draw, for
  # an hour or two, with the same creator links kept or dropped. A post past
  # the browsing cut, made private since, or chosen but no longer fitting is
  # not drawn, so it is not granted.
  #
  # The Tuner's pictures are granted as the banner is, their own category of
  # slides by integer post id (CREATOR_TUNER.md sec 6.2), with nothing to
  # merge back: a picture carries no creator link.
  #
  # A Matrix post the creator placed is drawn signed out, and so granted
  # here, only through the placed record #show writes first (operator,
  # 2026-11-01): Gate 3 lifted for it, no other gate. A placed post another
  # gate refuses is never drawn, so never granted.
  def grant_anonymous_draw
    hero, *minis, banner, _pictures = MembersOnly.anonymous_landing(
      [@draw[:hero], *@draw[:minis], { slides: [@draw[:banner]].compact }, { slides: @draw[:harmonics].filter_map { |card| card[:picture] }}],
      safe_mode: CurrentUser.safe_mode?,
    )
    @draw = @draw.merge(hero: hero, minis: minis, banner: banner[:slides].first)
  end

  # --- join requests: the visitor's acts (reached through update) ---

  # A visitor's own request: filed into a group this creator opened, or
  # withdrawn while it waits. Signed out gets the members-only 404, as every
  # write here does. Missing, closed and another creator's group read alike.
  def file_join_request
    MembersOnly.require!(CurrentUser.user)
    viewer = CurrentUser.user
    notice = if params.key?(:join_withdraw)
      asked = CreatorJoinRequest.where(user: viewer, creator_group_id: @gallery.creator_groups.select(:id)).find_by(id: params[:join_withdraw])
      if asked.nil?
        "There is no request of yours to withdraw here; it may already have been answered."
      else
        asked.withdraw!(by: viewer)
        "Your request to join #{asked.creator_group.name} is withdrawn."
      end
    else
      group = @gallery.creator_groups.where(open_to_requests: true).find_by(id: params[:join_group])
      if group.nil?
        NOT_TAKING_REQUESTS
      else
        CreatorJoinRequest.file!(group, viewer, note: params[:note].to_s)
        "You asked to join #{group.name}. #{@gallery.title.presence || @gallery.slug} decides; the answer shows here."
      end
    end
    redirect_to creator_gallery_path(@gallery, anchor: "creator-join"), notice: notice
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
    words = e.is_a?(ActiveRecord::RecordInvalid) ? e.record.errors.full_messages.join(" ") : "You already asked to join that group."
    redirect_to creator_gallery_path(@gallery, anchor: "creator-join"), notice: words
  end

  # Shared by the owner gate's exemption and update's first line: one method,
  # so the two can never disagree about which request skipped the gate.
  def join_request?
    action_name == "update" && (params.key?(:join_group) || params.key?(:join_withdraw))
  end

  # A held gallery's creator redeeming its claim code: not the owner yet, by
  # definition, so the owner gate is skipped for exactly this and update's
  # first lines return for it.
  def claim_redemption? = action_name == "update" && params.key?(:redeem_claim_code)

  def visitor_write? = join_request? || claim_redemption?

  # --- gallery presets (gallery gift, coordinator #1389 item 4; through update) ---

  # The Owner's acts on presets, one per request: look_preset=save (this held
  # gallery's look, as preset_name), default (preset_id becomes the default
  # for new galleries) or apply (preset_id onto this gallery, which then
  # auto-fills). Not `preset`: that names the interface (ExperiencePreset).
  def look_preset_write
    owner = CurrentUser.user
    raise User::PrivilegeError, "Gallery presets are the site Owner's alone." unless owner.is_owner?

    act = params[:look_preset]
    raise ActionController::BadRequest, "Unknown preset action \"#{act}\": look_preset is save, default or apply." unless act.in?(%w[save default apply])

    if act == "save"
      saved = CreatorGalleryPreset.save_from!(@gallery, name: params[:preset_name], by: owner)
      return redirect_to(edit_creator_gallery_path(@gallery), notice: "Saved this look as the preset \"#{saved.name}\".")
    end

    preset = CreatorGalleryPreset.find(params.expect(:preset_id))
    if act == "default"
      preset.make_default!(by: owner)
      notice = "\"#{preset.name}\" is now the look every new gallery starts with."
    else
      preset.apply_to!(@gallery, by: owner)
      notice = "Applied \"#{preset.name}\": this gallery has its look now, and a band with no chosen posts shows its newest fitting ones."
    end
    redirect_to edit_creator_gallery_path(@gallery), notice: notice
  rescue ActiveRecord::RecordInvalid => e
    redirect_to edit_creator_gallery_path(@gallery), notice: "Not saved: #{e.record.errors.full_messages.join("; ")}."
  end

  # --- claim codes (gallery gift, coordinator #1389 item 3; through update) ---

  # The Owner's: a new code for this held gallery, shown once, here.
  def issue_claim_code
    @claim_code = @gallery.issue_claim_code!(by: CurrentUser.user)
    respond_to do |format|
      format.html { render :claim_code }
      format.json { render json: { ok: true, code: @claim_code, expires_at: @gallery.claim_code_expires_at } }
    end
  end

  # The creator's: signed in with Matrix (the verified identity on the
  # booru's own session, never an API key) and to the booru, unbanned -- the
  # two sessions linking an account needs. The gallery takes that identity.
  def redeem_claim_code
    verified = claim_identity!
    user = CurrentUser.user
    code = params[:redeem_claim_code].to_s
    mine = CreatorGallery.where.not(id: @gallery.id).find_by(matrix_id: verified)
    return render_replace_confirm(mine, code, user) if mine && !params[:confirm_replace] && @gallery.claim_code_live?(code)

    held_slug = @gallery.slug
    refusal = @gallery.redeem_claim_code!(code, matrix_id: verified, user: user, replace: (CreatorGallery.find_by(id: params[:replace_gallery]) if mine),
                                                keep_harmonics: params[:keep_harmonics])
    if refusal && mine && @gallery.reload.claim_code_live?(code)
      return render_replace_confirm(mine, code, user, refusal: refusal)
    end
    return redirect_to(creator_gallery_path(@gallery), notice: refusal) if refusal

    replaced = " It took the place of your old gallery and keeps its address, #{@gallery.slug}." if mine
    redirect_to edit_creator_gallery_path(@gallery, view: "identity"),
                notice: "#{held_slug} is yours now.#{replaced} It is still private: open it to everyone from its settings when you are ready."
  end

  # REPLACING A GALLERY (coordinator #2235): the account already has one, so
  # the code, entered right, first shows what replacing it would do
  # (CreatorGallery#handover_plan); nothing changes until they confirm.
  def render_replace_confirm(mine, code, user, refusal: nil)
    @plan = @gallery.handover_plan(mine, user: user)
    return redirect_to(creator_gallery_path(@gallery), notice: @plan.refusal) if @plan.refusal

    @replacing = mine
    @code = code
    @refusal = refusal
    render :replace, status: refusal ? 422 : 200
  end

  # --- the panel: the creator's acts (reached through update) ---

  # Why this viewer may not use the panel, in words that say what to do, or
  # nil when they may: an admin, or the verified owner signed in as the
  # page's linked, unbanned booru account.
  def panel_refusal
    return nil if CurrentUser.user.is_admin?
    return nil if owner_signed_in? && @gallery.user_id == CurrentUser.user.id

    if @gallery.user.nil?
      "Who sees your posts is set here once this page is linked to your booru account. Use \"Link this page to my booru " \
        "account\" below, signed in to the booru as yourself."
    elsif @gallery.user.is_banned? || CurrentUser.user.is_banned?
      "A banned account cannot change who sees its posts. Ask an admin."
    else
      "Sign in to the booru as #{@gallery.user.name} to manage who sees your posts."
    end
  end

  def require_panel_writer!
    refusal = panel_refusal
    raise User::PrivilegeError, refusal if refusal
  end

  # One act, under the gallery's row lock, asked again on the reloaded row;
  # the model call is the write, and logs itself.
  def panel_write
    act = params[:panel].to_s
    raise ActionController::BadRequest, "Unknown panel action \"#{act}\". Reload the page and try again." unless PANEL_ACTS.key?(act)

    require_panel_writer!
    # A write on one group, refused or not, comes back with that group open.
    stay = (PANEL_ACTS.fetch(act) == :group) ? { open_group: params[:group_id].to_i } : {}
    notice, extra = @gallery.with_lock do
      require_panel_writer!
      send(:"panel_#{act}")
    end
    panel_redirect(act, stay.merge(extra.to_h), notice)
  rescue Refused, CreatorAudienceGroup::Refusal => e
    panel_redirect(act, stay, e.message)
  rescue ActiveRecord::RecordInvalid => e
    panel_redirect(act, stay, e.record.errors.full_messages.join(" "))
  rescue ActiveRecord::RecordNotUnique
    panel_redirect(act, stay, "Someone else changed this at the same moment. Reload the page and try again.")
  rescue CreatorPrefixes::ConfigError => e
    # Fork: words only, as the edit page's claim offers (BUR review
    # 2026-10-19); what is wrong with the list goes to the log.
    Rails.logger.error("creator panel @#{@gallery.slug}: #{act} not saved, the creator-prefix list is broken: #{e.message}")
    panel_redirect(act, stay, "Not saved: the creator-prefix list is broken; the server log says what is wrong. The site owner fixes the list, then try again.")
  end

  # --- TIMED LINKS (CreatorTimedLinks; CREATOR_REACH sec 2) ---------------
  # PATCH creators/:slug with timed_link=create (post_ids, title, ends_on) or
  # timed_link=end (hash): the same writer as the panel (panel_refusal), and
  # back to the editor's Timed links panel with what happened.

  # [Listing, nil], or [nil, words for the panel]. The editor still draws
  # when sampling is down; the panel says so and the log says why.
  def timed_links_listing
    links = CreatorTimedLinks.new(@gallery)
    return [nil, "Timed links are not switched on yet on this site."] unless links.configured?

    [links.list, nil]
  rescue CreatorTimedLinks::Failure => e
    Rails.logger.error("creator timed links @#{@gallery.slug}: listing failed: #{e.message}")
    [nil, "Your timed links cannot be shown right now: the link service did not answer. The site owner has been told in the server log."]
  end

  def timed_link_write
    act = params[:timed_link].to_s
    raise ActionController::BadRequest, "Unknown timed link action \"#{act}\". Reload the page and try again." unless act.in?(%w[create end])

    require_panel_writer!
    links = CreatorTimedLinks.new(@gallery)
    notice = (act == "create") ? timed_link_create(links) : timed_link_end(links)
    log_change((act == "create") ? "made a timed link to some of your posts" : "ended one of your timed links")
    redirect_to edit_creator_gallery_path(@gallery, anchor: TIMED_LINKS_ANCHOR), notice: notice
  rescue Refused, CreatorTimedLinks::Refused => e
    redirect_to edit_creator_gallery_path(@gallery, anchor: TIMED_LINKS_ANCHOR), notice: e.message
  rescue CreatorTimedLinks::Failure => e
    Rails.logger.error("creator timed links @#{@gallery.slug}: #{act} failed: #{e.message}")
    redirect_to edit_creator_gallery_path(@gallery, anchor: TIMED_LINKS_ANCHOR), notice: TIMED_LINK_FAILED
  end

  def timed_link_create(links)
    ids = params[:post_ids].to_s.scan(/\d+/).map(&:to_i).uniq
    raise Refused, "Write the numbers of the posts to show, for example 1234 5678." if ids.empty?
    raise Refused, "A timed link shows at most #{CreatorTimedLinks::MAX_POSTS} posts; you listed #{ids.size}. Take some off." if ids.size > CreatorTimedLinks::MAX_POSTS

    found = Post.where(id: ids).index_by(&:id)
    owners = CreatorControl.controller_gallery_ids(found.values)
    posts = ids.map do |id|
      post = found[id]
      # Missing, hidden from the creator and not theirs read alike.
      raise Refused, format(NOT_YOUR_POST, id) if post.nil? || post.hidden_from?(CurrentUser.user) || owners.fetch(id, []).exclude?(@gallery.id)

      post
    end
    ends_on = timed_link_end_date
    max_days = links.list.max_days
    link = links.create(posts: posts, title: params[:title], ends_on: ends_on, max_days: max_days)
    "Made: #{link.url} -- it shows #{link.post_count} #{"post".pluralize(link.post_count)} until the end of #{ends_on.iso8601}."
  end

  def timed_link_end(links)
    links.finish(params[:hash])
    "Ended. That address shows nothing from now on."
  end

  def timed_link_end_date
    date = params[:ends_on].to_s.strip
    raise Refused, "Pick the last day the link should work." if date.empty?
    raise Refused, "Write the end date as YYYY-MM-DD." unless date.match?(/\A\d{4}-\d{2}-\d{2}\z/)

    Date.iso8601(date)
  rescue Date::Error
    raise Refused, "Write the end date as YYYY-MM-DD."
  end

  # Back to the block the act answers on, or to the one group left open.
  def panel_redirect(act, place, notice)
    anchor = place[:open_group] ? "creator-panel-group-#{place[:open_group]}" : PANEL_ACTS.fetch(act)
    redirect_to identity_path(**place, anchor: anchor), notice: notice
  end

  def panel_default_audience
    audience = params[:audience].to_s
    raise Refused, "Choose Everyone, Members of my groups or Private, then save." unless audience.in?(CreatorGallery::AUDIENCES)

    ids = panel_group_ids
    dropped = ids.any? && audience == "private"
    ids = [] if dropped
    changed = @gallery.set_default_audience!(audience, by: CurrentUser.user, group_ids: ids)
    # Dropped ticks are said even when nothing else changed.
    not_kept = " #{GROUPS_NOT_KEPT.fetch(audience)}" if dropped
    return "Nothing changed.#{not_kept}" if changed.nil?

    labels = @gallery.creator_groups.where(name: changed).order(:name).map(&:label)
    "Who sees your posts: #{CreatorGallery.audience_words(audience, labels)}.#{not_kept}"
  end

  def panel_post_audience
    post = panel_post(params[:post_id])
    audience = params[:audience].to_s
    raise Refused, "Choose your default, Everyone, Members of my groups or Private, then save." unless audience.in?(CreatorPostAudience::AUDIENCES)

    ids = panel_group_ids
    dropped = ids.any? && audience.in?(CreatorAudienceGroup::GROUPLESS)
    ids = [] if dropped
    row = CreatorPostAudience.set!(post, gallery: @gallery, audience: audience, by: CurrentUser.user, group_ids: ids)
    words = (audience == "inherit") ? "back to your default" : CreatorGallery.audience_words(audience, @gallery.creator_groups.where(id: ids).order(:name).map(&:label))
    not_kept = " #{GROUPS_NOT_KEPT.fetch(audience)}" if dropped
    notice = row.nil? ? "Nothing changed.#{not_kept}" : "Post ##{post.id}: #{words}.#{not_kept}"
    [notice, { post_id: post.id }]
  end

  def panel_make_group
    base = CreatorControl.master_tags(@gallery.matrix_id).first
    if base.nil?
      master = CreatorPrefixes.visibility_config[:entries].find { |e| ArtistClaim.master?(e) }&.prefix
      raise Refused, "Groups are named for your #{master} tag, which only a Matrix account on #{Danbooru.config.fourier_matrix_server_name} has; #{@gallery.matrix_id} is not."
    end

    suffix = params[:suffix].to_s.strip.downcase
    group = CreatorGroup.make!(@gallery, name: "#{base}_#{suffix}", tier: suffix[/\Atier_(\d+)\z/, 1]&.to_i, by: CurrentUser.user,
                                         open_to_requests: params[:open_to_requests].to_s.truthy?)
    ["Made #{group.name}#{", open to requests" if group.open_to_requests}.", { open_group: group.id }]
  end

  def panel_group_requests
    group = panel_group
    open = params[:open_to_requests].to_s.truthy?
    return "Nothing changed." if group.open_to_requests!(open, by: CurrentUser.user).nil?

    open ? "People can now ask to join #{group.name} from your page." : "#{group.name} no longer takes requests; any already waiting stay for you to answer."
  end

  def panel_dissolve_group
    group = panel_group
    group.dissolve!(by: CurrentUser.user)
    "Dissolved #{group.name}."
  end

  def panel_add_member
    group = panel_group
    user = panel_user(params[:user_name])
    until_time = panel_until
    membership = group.add_member!(user, by: CurrentUser.user, expires_at: until_time)
    return "Nothing changed." if membership.nil?

    let_in_words(user, group, until_time)
  end

  def panel_remove_member
    group = panel_group
    member = group.memberships.find_by(user_id: params[:user_id])&.user
    raise Refused, "That person is not in #{group.name} (they may already have been removed)." if member.nil?

    group.remove_member!(member, by: CurrentUser.user)
    "#{member.name} is no longer in #{group.name}."
  end

  def panel_set_rule
    user = panel_user(params[:user_name])
    post = params[:post_id].present? ? panel_post(params[:post_id]) : nil
    rule = params[:rule].to_s
    raise Refused, "Choose Let in or Keep out." unless rule.in?(CreatorUserRule::RULES)

    row = CreatorUserRule.set!(@gallery, user, rule: rule, by: CurrentUser.user, post: post)
    return "Nothing changed." if row.nil?

    where = post ? "post ##{post.id}" : "all your posts"
    (rule == CreatorUserRule::BLOCK) ? "#{user.name} is kept out of #{where}." : "#{user.name} is let in to #{where}."
  end

  def panel_clear_rule
    rule = CreatorUserRule.where(creator_gallery: @gallery, post_id: params[:post_id].presence).find_by(user_id: params[:user_id])
    # A rule on a post hidden from the writer is no setting the panel shows
    # (CreatorPanelComponent#still_mine, boo.122 E1).
    raise Refused, "There is no such setting on your posts (it may already be gone)." if rule.nil? || rule.post&.hidden_from?(CurrentUser.user)

    CreatorUserRule.clear!(@gallery, rule.user, by: CurrentUser.user, post: rule.post)
    "Removed the setting for #{rule.user.name}#{" on post ##{rule.post_id}" if rule.post_id}."
  end

  def panel_approve_request
    asked = panel_request
    until_time = panel_until
    asked.approve!(by: CurrentUser.user, expires_at: until_time)
    let_in_words(asked.user, asked.creator_group, until_time, kept: asked.kept_membership)
  end

  # What letting `user` into `group` did, built from what was written: a
  # membership already held is kept with its own end (approve!), and a
  # creator-wide block still keeps them out (Q8). Never a date or an access
  # that enforcement will not apply.
  def let_in_words(user, group, until_time, kept: nil)
    blocked = CreatorUserRule.exists?(creator_gallery: @gallery, user: user, post_id: nil, rule: CreatorUserRule::BLOCK)
    if kept
      ends = kept.expires_at ? "until #{kept.expires_at.to_date}" : "no end"
      "#{user.name} was already in #{group.name} (#{ends}); that membership was kept#{" and the date you gave was not applied" if until_time}. " \
        "Use Renew or Add someone on the group to change its end.#{" #{BLOCK_BEATS_MEMBERSHIP.upcase_first}" if blocked}"
    elsif blocked
      "#{user.name} is now in #{group.name}#{", until #{until_time.to_date}" if until_time}, but #{BLOCK_BEATS_MEMBERSHIP}"
    else
      "#{user.name} can now see what #{group.name} sees#{", until #{until_time.to_date}" if until_time}."
    end
  end

  def panel_refuse_request
    asked = panel_request
    asked.reject!(by: CurrentUser.user, note: params[:note].to_s)
    "Refused #{asked.user.name}'s request to join #{asked.creator_group.name}."
  end

  # --- the panel's lookups: every id through this gallery ---

  def panel_group
    @gallery.creator_groups.find_by(id: params[:group_id]) or
      raise Refused, "That group is not one of yours (or no longer exists). Reload the page and try again."
  end

  # The ticked groups, each one this gallery's own.
  def panel_group_ids
    ids = Array(params[:group_ids]).compact_blank.map(&:to_i).uniq
    if (ids - @gallery.creator_groups.where(id: ids).pluck(:id)).any?
      raise Refused, "That group is not one of yours (or no longer exists). Reload the page and try again."
    end

    ids
  end

  # A post this gallery controls now; missing, not-yours and hidden from the
  # writer read alike -- a jailed post is hidden from its creator too, and the
  # panel wrote audiences and rules on one (boo.122 E1; the timed-link door
  # above already asked hidden_from?).
  def panel_post(id)
    post = Post.find_by(id: id.to_s.strip.delete_prefix("#").presence)
    return post if post && !post.hidden_from?(CurrentUser.user) && CreatorControl.controller_gallery_ids([post]).fetch(post.id).include?(@gallery.id)

    raise Refused, format(NOT_YOUR_POST, id.to_s.strip.delete_prefix("#").to_i)
  end

  def panel_user(name)
    User.find_by_name(name.to_s.strip) or
      raise Refused, "No booru account is called \"#{name.to_s.strip}\". Check the spelling; the name field suggests names as you type."
  end

  def panel_request
    CreatorJoinRequest.where(creator_group_id: @gallery.creator_groups.select(:id)).find_by(id: params[:request_id]) or
      raise Refused, "That request is not waiting here (it may have been withdrawn or answered already)."
  end

  # "until" as the end of that day in the site's time zone, or nil.
  def panel_until
    date = params[:until].to_s.strip
    return nil if date.empty?
    raise Refused, "Write the date as YYYY-MM-DD, or leave it empty for no end." unless date.match?(/\A\d{4}-\d{2}-\d{2}\z/)

    Date.iso8601(date).in_time_zone.end_of_day
  rescue Date::Error
    raise Refused, "Write the date as YYYY-MM-DD, or leave it empty for no end."
  end

  # A held gallery is the Owner's alone until its creator claims it. To anyone
  # else it is not there: every action answers exactly as an address with no
  # gallery does, so its page cannot be found by guessing addresses. The one
  # way in is a claim code, entered at the gallery's address; at an address
  # with no gallery a code is refused as a wrong one, after the same sign-in
  # check. A visitor signed in with Matrix finds the code box on the page an
  # address with no gallery answers, held or not.
  def load_gallery
    slug = params.expect(:slug)
    @gallery = CreatorGallery.find_by(slug: slug)
    return if @gallery && (!@gallery.held? || CurrentUser.user.is_owner? || claim_redemption?)

    if claim_redemption?
      claim_identity!
      skip_authorization
      redirect_to creator_gallery_path(slug), notice: CreatorGallery::CLAIM_CODE_REFUSED
    elsif action_name == "show" && request.format.html? && claim_identity.present?
      skip_authorization
      @slug = slug
      render :unclaimed, status: 404
    else
      raise ActiveRecord::RecordNotFound
    end
  end

  # The verified Matrix identity a claim code is entered under: from the
  # booru's own session, never an API key (see the header).
  def claim_identity = (FourierIdentity.current(request) unless api_request?)

  # Redeeming a code needs both sessions linking an account needs: Matrix and
  # the booru, unbanned.
  def claim_identity!
    verified = claim_identity
    user = CurrentUser.user
    if verified.blank? || user.is_anonymous? || user.is_banned?
      raise User::PrivilegeError, "Sign in with Matrix, as the account this gallery is for, and to the booru, then enter the code again."
    end

    verified
  end

  # The write gate: the request's VERIFIED Matrix identity must match this page's
  # owner, or the current Danbooru user must be an admin. A held gallery, and
  # any request asking for build-as, is the Owner's alone (require_builder!).
  def require_owner!
    return require_builder! if @gallery.held? || params[:build_as].present?
    return if owner_identity?
    return if CurrentUser.user.is_admin?

    # Names no Matrix account: a page that keeps its contact or itself private
    # must not hand the handle to whoever asks for its editor.
    raise User::PrivilegeError, "This page can only be edited by its owner, or by an admin. " \
                                "If it is yours, open #{creator_gallery_url(@gallery)}, use \"Sign in with Matrix\" there as the Matrix account it belongs to, " \
                                "then use Edit Gallery again."
  end

  # The request's verified identity is this page's, on a request the booru's
  # own session authenticates (see the header: never an API-key request).
  def owner_identity?
    !api_request? && FourierIdentity.matches?(request, @gallery.matrix_id)
  end

  def api_request? = SessionLoader.new(request).has_api_authentication?

  # A HELD GALLERY (gallery gift; coordinator #1389, approved 2026-12-13) is
  # built by the Owner alone, and only ever as its creator will see it. Asked
  # of every request, so a page that was held when it loaded and was claimed
  # since is refused rather than built.
  def require_builder!
    raise User::PrivilegeError, "Build-as is for a held gallery only: #{@gallery.handle} belongs to a Matrix account, and its owner edits it." unless @gallery.held?
    raise User::PrivilegeError, "A held gallery is built by the site Owner only." unless CurrentUser.user.is_owner?
  end

  # Run the editor's decisions as the curator they are for: on a held
  # gallery its build viewer, with CurrentUser swapped and no request
  # (CreatorGalleryBuildViewer#as_current); otherwise whoever is signed in.
  #
  # @yieldparam viewer [User]
  def as_curator
    return yield(CurrentUser.user) unless @gallery.held?

    viewer = @gallery.build_viewer
    viewer.as_current { yield viewer }
  end

  # The creator at work on their own gallery: its verified identity, or its
  # linked account.
  def owner_acting? = owner_identity? || (@gallery.user_id.present? && CurrentUser.id == @gallery.user_id)

  # Someone not its creator opened this gallery's editor or Identity
  # dashboard: logged once per gallery per session, where only admins read,
  # and so told to the creator (CreatorCanaryAlert). A held gallery's is
  # build-as, which its creator hears of when they claim it.
  def log_editor_open
    return if owner_acting?

    logged = session[:editor_open_logged] = Array(session[:editor_open_logged])
    return if logged.include?(@gallery.id)

    if @gallery.held?
      ModAction.log("opened held gallery #{@gallery.slug} to build it as its creator will see it", :creator_gallery_build_as, subject: @gallery, user: CurrentUser.user)
    else
      ModAction.log("opened the editor of creator page #{@gallery.handle}", :creator_gallery_editor_open, subject: @gallery, user: CurrentUser.user)
    end
    logged << @gallery.id
  end

  # A change by someone not its creator, through a door no model logs:
  # logged where only admins read, and so told to the creator
  # (CreatorCanaryAlert). `what` finishes "they ...", and names no address.
  def log_change(what)
    return if owner_acting?

    ModAction.log("changed the creator page #{@gallery.handle}: #{what}", :creator_gallery_change, subject: @gallery, user: CurrentUser.user, canary: what)
  end

  # "Send me a test alert" (the View-as banner; #1800 condition 2): the
  # creator's own, never an admin's, through the same spool and sender as
  # every alert. Back to the post page it was asked from.
  def send_test_alert
    raise User::PrivilegeError, "Only this gallery's creator can send themselves a test alert: sign in with Matrix as #{@gallery.handle}." unless owner_identity?

    CreatorCanaryAlert.self_test!(@gallery)
    redirect_to post_path(params.expect(:post_id).to_i, view_as: params.expect(:view_as).presence_in(ViewAs::MODES)),
                notice: "Test alert asked for. It reaches you in Matrix within a minute or two, from Fourier-chan; this banner says when it was sent."
  end

  # A held gallery for the creator tag `held_tag`: private, no Matrix ID, and
  # holding an approved claim on the tag, by the Owner, so the claim machinery
  # gives it the tag's posts (CreatorControl). Refused, naming why, when the
  # tag is not a locked creator tag or another gallery holds it already.
  def create_held
    raise User::PrivilegeError, "A held gallery is made by the site Owner only." unless CurrentUser.user.is_owner?
    @identity = api_request? ? nil : FourierIdentity.current(request)

    tag = Artist.normalize_name(params.dig(:creator_gallery, :held_tag).to_s.strip)
    @gallery = CreatorGallery.new(gallery_params.merge(slug: tag, held_since: Time.zone.now, page_private: true))
    CreatorGalleryPreset.default&.apply_to(@gallery)
    refusal = ArtistClaim.refusal(tag, nil, by_review: true)
    if refusal
      @gallery.errors.add(:base, refusal)
      return render(:new, status: 422)
    end

    CreatorGallery.transaction do
      artist = Artist.find_or_create_by!(name: tag)
      @gallery.save!
      ArtistClaim.create!(artist: artist, creator_gallery: @gallery, by_review: true).approve!(by: CurrentUser.user)
    end
    redirect_to edit_creator_gallery_path(@gallery)
  rescue ActiveRecord::RecordInvalid => e
    @gallery.errors.add(:base, "No held gallery made for #{tag}: #{e.record.errors.full_messages.join("; ")}")
    render :new, status: 422
  end

  # The verified owner, signed in to the booru as well and not banned: both
  # sessions at once, which is what linking an account or claiming a tag
  # needs. No admin override -- an admin is not the creator.
  def owner_signed_in?
    owner_identity? && !CurrentUser.user.is_anonymous? && !CurrentUser.user.is_banned?
  end

  def require_owner_signed_in!
    return if owner_signed_in?

    raise User::PrivilegeError, "Sign in to the booru (an unbanned account), with this page's Matrix identity, to do that."
  end

  # matrix_id is never mass-assigned: create reads it on its own (the
  # verified header, or an admin's explicit value) and nothing changes it
  # after. It is dropped before permit because unpermitted parameters raise
  # here (config/application.rb), which turned the admin's own "Matrix ID"
  # field on the new-page form into a 403.
  def gallery_params
    params.fetch(:creator_gallery, {}).except(:matrix_id, :held_tag).permit(:title, :bio, :matrix_contact, :page_private, :show_contact)
  end

  def slug_from(mxid)
    mxid.to_s.sub(/\A@/, "").split(":").first
  end

  def respond_change
    respond_to do |format|
      format.html { redirect_to edit_creator_gallery_path(@gallery) }
      format.json { render json: { ok: true, posts: @gallery.creator_gallery_posts.count, messages: @gallery.creator_gallery_messages.count } }
    end
  end
end
