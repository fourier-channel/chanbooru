# frozen_string_literal: true

# A post page drawn as someone else sees it (coordinator #1727 and #1732; the
# Developer, 2026-12-13). ?view_as=member draws it as a signed-in Member who is
# not the post's creator sees it; ?view_as=visitor as a signed-out visitor
# does. The toggle is offered to the post's creator, whose creator-only data
# (FourierCreatorPrivacy) is what nobody else sees.
#
# IT ONLY TAKES AWAY. The page is drawn for a stand-in that never has more
# than the viewer asking:
#
#   member   a Member, or the viewer's own level when it is lower; in safe
#            mode when the viewer is; no booru id, so never the uploader; and
#            the viewer's own Matrix rooms, so a Matrix post shows as it does
#            to members of the same rooms.
#   visitor  User.anonymous in safe mode, the request without its Matrix
#            identity: what a signed-out request gets, the door a signed-out
#            visitor reaches a post page by included (MembersOnly).
#
# In both, CurrentUser.view_as is set, and FourierCreatorPrivacy answers that
# nobody is the creator: one clause at the one place that rule is written, so
# no path through the page can hand the creator's data out.
#
# Anyone may pass the parameter: for a viewer who is not the creator it draws
# the page with less, never more. The page under a stand-in is for looking:
# nothing is written as it, and no edit form is drawn.
class ViewAs
  MODES = %w[member visitor].freeze

  attr_reader :mode, :viewer

  # @param mode [String, nil] the ?view_as= value
  # @param viewer [User] the viewer asking
  # @param request [ActionDispatch::Request] their request
  # @param safe_mode [Boolean] whether they browse in safe mode
  # @return [ViewAs, nil] nil for no mode, or one not in MODES
  def self.for(mode, viewer:, request:, safe_mode:)
    new(mode.to_s, viewer: viewer, request: request, safe_mode: safe_mode) if MODES.include?(mode.to_s)
  end

  def initialize(mode, viewer:, request:, safe_mode:)
    @mode = mode
    @asker = viewer
    @asker_request = request
    @safe_mode = visitor? || safe_mode
    @request = visitor? ? without_identity(request) : request
    @viewer = visitor? ? User.anonymous : User.new(name: "Member", level: [viewer.level, User::Levels::MEMBER].min, created_at: viewer.created_at || Time.zone.now, age_check_pending: false)
  end

  def visitor?
    mode == "visitor"
  end

  # Who the page is drawn for, in the banner's words.
  def who
    visitor? ? "a signed-out visitor" : "a signed-in member who is not its creator"
  end

  # Run the block as the stand-in.
  def run(&)
    CurrentUser.set(user: viewer, safe_mode: @safe_mode, request: @request, view_as: mode, view_as_asker: @asker, &)
  end

  # Why the stand-in cannot open `post`, in the banner's words; nil when it
  # can. Only what the post's own creator may be told: a gated or flagged tag
  # is not named.
  def absent_reason(post)
    run do
      if post.safeblocked?
        rating = post.is_nsfw? ? "its rating is #{post.pretty_rating}" : "it carries a tag safe mode withholds"
        "#{rating}, and #{visitor? ? "signed-out visitors see" : "safe mode shows"} General and Sensitive posts only"
      elsif post.hidden_by_creator?(viewer)
        "its creator's audience setting keeps it from them"
      elsif post.hidden_by_matrix_rooms?(viewer)
        "it was posted in Matrix rooms they are not in"
      elsif post.hidden_from?(viewer) || !post.visible?(viewer)
        "the booru withholds it from them"
      elsif visitor? && !MembersOnly.anonymous_shown_post?(post.id, safe_mode: true)
        "signed-out visitors open a post only from a page that showed it to them (the newest posts, the front page, a featured creator's page), and none shows this one now"
      end
    end
  end

  # What the stand-in is handed of `post`'s creator-only data, asked of the
  # same readers the page and the generation-data route ask: the kinds that
  # came back, [] when nothing did -- which FourierCreatorPrivacy always
  # answers. Shown beside the canary's self-test (#1800 condition 2), so the
  # creator watches the refusal on screen as the alert reaches them.
  def creator_data_returned(post)
    run do
      [
        ("its generation data" if FourierGenerationMetadata.for_post(post) && FourierCreatorPrivacy.visible_to?(post, viewer, @request)),
        ("its private tags" if FourierTagSource.exists?(post: post, public: false) && FourierTagSource.private_visible_to?(post, viewer, request: @request)),
      ].compact
    end
  end

  # The gallery a test alert would go to, when the viewer asking is `post`'s
  # creator and has a gallery with a Matrix account; nil for anyone else.
  def test_alert_gallery(post)
    return nil unless FourierCreatorPrivacy.visible_to?(post, @asker, @asker_request)

    mxid = FourierIdentity.current(@asker_request)
    CreatorGallery.find_by(matrix_id: mxid) if mxid.present?
  end

  # The creator's latest test alert, its receipt read first; nil before one.
  def last_test_alert(gallery)
    CreatorCanaryAlert.collect_receipts
    gallery.creator_canary_alerts.where(kind: "self_test").order(:id).last
  end

  private

  # The request as one that carries no Matrix identity: a copy, so the
  # viewer's own request is untouched.
  def without_identity(request)
    ActionDispatch::Request.new(request.env.except(FourierIdentity::HEADER, "fourier_identity.from_proxy"))
  end
end
