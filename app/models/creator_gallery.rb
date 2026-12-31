# frozen_string_literal: true

# A creator's individualized presentation page: a curated selection of their
# posts, blog-style messages, and a Matrix contact link. Keyed by a Matrix
# identity (MXID); write access is gated to that identity or an admin (see
# CreatorGalleriesController + FourierIdentity).
#
# Or HELD (gallery gift, coordinator #1389, 2026-12-13): built by the Owner for
# a creator known only by their creator tag, before they have a Matrix
# account. A held gallery has no Matrix ID, held_since instead, and its posts
# are those of the tag it holds an approved claim on. Its slug is that tag.
class CreatorGallery < ApplicationRecord
  belongs_to :user, optional: true
  has_many :creator_gallery_posts, -> { order(:position, :id) }, dependent: :destroy, inverse_of: :creator_gallery
  has_many :posts, through: :creator_gallery_posts
  has_many :creator_gallery_messages, -> { order(created_at: :desc) }, dependent: :destroy, inverse_of: :creator_gallery
  # The Tuner's link cards (CREATOR_TUNER.md). The database cascades them with the gallery.
  has_many :creator_gallery_harmonics, -> { order(:position, :id) }, dependent: nil, inverse_of: :creator_gallery
  # Each post's applied view on this page, per place (CreatorGalleryPostView).
  has_many :creator_gallery_post_views, dependent: :delete_all
  # Claims are history (who asked, who decided), so a gallery that has filed
  # one is not deleted out from under it.
  has_many :artist_claims, dependent: :restrict_with_error
  # The same for its original characters (CharacterClaim).
  has_many :character_claims, dependent: :restrict_with_error
  # The creator's visibility panel (CREATOR_VISIBILITY sections 4-5). The
  # database cascades these away with the gallery; nothing else depends on
  # them.
  has_many :creator_groups, dependent: nil
  # Who was told what about this gallery (the creator-data canary).
  has_many :creator_canary_alerts, dependent: :delete_all

  # Who sees this creator's posts when a post says nothing of its own: public
  # (whoever the site already lets see it), groups (members of the groups in
  # its audience) or private (the creator and the users they name, never a
  # group: Q9). What each means is
  # CreatorVisibility's to decide.
  #
  # NULL until the creator chooses, decided as public -- but kept apart from
  # a chosen public, because Q7 (2026-10-07) opens a creator's Matrix-posted
  # image on the booru only on THEIR allow, "public" among them. Once chosen,
  # it cannot be unset again.
  AUDIENCES = %w[public groups private].freeze

  # A slug is the Matrix localpart, spelled as the homeserver issues it. Also
  # what a tag's <q> must be for a move onto <name>_(<q>) to give <q> anything
  # (CharacterClaim.move_refusal).
  SLUG = %r{\A[a-z0-9._=\-/]+\z}

  validates :slug, presence: true, uniqueness: true, format: { with: SLUG }
  validates :matrix_id, presence: true, uniqueness: true, unless: :held?
  validates :matrix_id, absence: true, if: :held?
  validates :title, length: { maximum: 120 }
  # A browser sends a text box's line breaks as CRLF but counts each as one
  # character against maxlength; store LF so the limit means the same thing.
  normalizes :bio, with: ->(bio) { bio.gsub("\r\n", "\n") }
  validates :bio, length: { maximum: 4000 }
  validates :default_audience, inclusion: { in: AUDIENCES }, unless: -> { default_audience.nil? && !default_audience_changed? }
  validates :page_private, :show_contact, inclusion: { in: [true, false], message: "must be on or off" }

  # Landing-page promotion. Timestamps, not flags: promoted wants an order, and
  # "creator of the month" wants history -- setting this month's feature must
  # not erase who it was last month.
  # `id: :desc` is a TIE-BREAK, not decoration. Two galleries promoted in the
  # same request share a promoted_at to the microsecond, and an unstable sort
  # then reorders the front page between one render and the next for no reason
  # a reader could name.
  scope :promoted, -> { where.not(promoted_at: nil).order(promoted_at: :desc, id: :desc) }

  # HOW MANY THE LANDING PAGE TAKES, stated once.
  #
  # It used to be stated twice and the two disagreed. LandingShowcase took
  # `promoted.limit(6)` flat; LandingController took `promoted`, removed the
  # current feature, THEN limited to 6. So the carousel row and the card row
  # beneath it could draw from different sets of galleries -- off by one
  # whenever a gallery was both featured and promoted, which is a state the
  # admin console will make ordinary.
  #
  # The exclusion is gone rather than copied to the other caller. Its stated
  # reason was that the feature "is shown in its own section, so it does not
  # also appear in the row underneath it", and that section no longer exists --
  # the operator superseded it on 2026-09-17. Nothing writes featured_at
  # either, so the exclusion has never once removed a gallery in production.
  LANDING_LIMIT = 6

  # A private page is never one of them: the front page shows its name, its
  # banner and its posts to anyone (operator, 2026-10-24).
  def self.landing_promoted(limit = LANDING_LIMIT)
    promoted.where(page_private: false).limit(limit)
  end

  # The current feature is simply the most recently featured one. No cron job,
  # no month arithmetic, nothing to expire: setting a new feature is the whole
  # act, and until someone does, last month's stands rather than the page
  # showing an empty slot.
  # PARKED, 2026-09-17, and deliberately not deleted.
  #
  # featured_at backed "Creator of the month", a single gallery in its own
  # section on the landing page. That section is gone: the idea became the
  # plural "Featured Creators" carousel row, which is configured by ARTIST TAGS
  # on the landing console and does not read this column.
  #
  # It is kept for the expansion the operator named -- pinning a GALLERY to
  # that row rather than a tag -- which is what this column already models.
  # NOTHING READS IT TODAY and nothing ever wrote it; if that expansion is
  # dropped, drop the column with it rather than leaving a plausible name
  # attached to nothing, which is exactly what made it cost an afternoon to
  # work out the difference between this and promoted_at.
  def self.current_feature
    where.not(featured_at: nil).order(featured_at: :desc).first
  end

  before_validation :default_contact
  # When the page gains its Matrix ID: at creation, or when a held gallery is
  # claimed (redeem_claim_code!).
  after_save :close_groups_named_for_me, if: -> { saved_change_to_matrix_id? && matrix_id.present? }
  # Ownership a tag move assigned to this name before this page existed
  # (CharacterClaim::HELD) is this page's from the moment it is saved under
  # that name.
  after_save -> { CharacterClaim.take_up_held!(self) }, if: :saved_change_to_slug?

  # URL key is the slug (Matrix localpart), not the numeric id.
  def to_param = slug

  def held? = held_since.present?

  # What the logs and an admin's lists call this gallery: its Matrix ID, or
  # for a held one the creator tag it is held for.
  def handle = matrix_id || "held gallery #{slug}"

  # The viewer a held gallery is built as: the account its creator will have
  # once they claim it (CreatorGalleryBuildViewer).
  def build_viewer
    raise User::PrivilegeError, "Build-as is for a held gallery only: #{handle} belongs to a Matrix account." unless held?

    CreatorGalleryBuildViewer.for(self)
  end

  # CLAIM CODES (gallery gift, coordinator #1389 item 3). The Owner issues a
  # one-time code on a held gallery and gets it to its creator by whatever
  # means he trusts: the booru cannot know that a Matrix account is the poster
  # a creator tag names, so a person vouches. Only the digest is kept. Twenty
  # Crockford base32 characters (100 bits), so a plain SHA-256 is enough and
  # no guess is worth making; typed in any case, with or without the dashes.
  CLAIM_CODE_DAYS = 30
  CLAIM_CODE_ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
  CLAIM_CODE_REFUSED = "That code does not open this gallery: it is wrong, expired or already used. Ask the site owner for a new one."

  def self.claim_code_digest(code)
    Digest::SHA256.hexdigest(code.to_s.upcase.gsub(/[^0-9A-Z]/, "").tr("ILO", "110"))
  end

  # A new code for this held gallery, replacing any before it, logged where
  # only admins read (never the code itself).
  #
  # @return [String] the code, which is shown once and kept nowhere
  def issue_claim_code!(by:)
    raise User::PrivilegeError, "A claim code is issued by the site Owner only." unless by&.is_owner?
    raise User::PrivilegeError, "A claim code is for a held gallery only: #{handle} belongs to a Matrix account already." unless held?

    code = Array.new(20) { CLAIM_CODE_ALPHABET[SecureRandom.random_number(CLAIM_CODE_ALPHABET.size)] }.join.scan(/.{5}/).join("-")
    transaction do
      replaced = claim_code_digest.present?
      update!(claim_code_digest: self.class.claim_code_digest(code), claim_code_expires_at: CLAIM_CODE_DAYS.days.from_now)
      ModAction.log("issued a claim code for #{handle}, good until #{claim_code_expires_at.to_date}#{"; the code issued before no longer works" if replaced}",
                    :creator_gallery_gift, subject: nil, user: by)
    end
    code
  end

  def claim_code_live?(code)
    live = held? && claim_code_digest.present? && claim_code_expires_at.future?
    live && ActiveSupport::SecurityUtils.secure_compare(self.class.claim_code_digest(code), claim_code_digest)
  end

  # The creator redeems the code: the gallery takes their verified Matrix ID
  # and their booru account, stops being held, and keeps everything else --
  # its look, its posts, its claim on the creator tag. An account that already
  # has a gallery redeems it by REPLACING that one (`replace:`, after the
  # confirm page; take_place_of!). Under both rows' locks, taken in id order,
  # so two redemptions of one code cannot both win.
  #
  # @param replace [CreatorGallery, nil] the account's own gallery, confirmed
  # @param keep_harmonics [Array<Integer>, nil] the Tuner channels that stay
  #   shown, when the two galleries' together pass the cap
  # @return [String, nil] why not, in words that say what to do; nil when the
  #   gallery is now theirs
  def redeem_claim_code!(code, matrix_id:, user:, replace: nil, keep_harmonics: nil)
    transaction do
      CreatorGallery.where(id: [id, replace&.id].compact).order(:id).lock.load
      reload
      next CLAIM_CODE_REFUSED unless claim_code_live?(code)

      held_slug = slug
      mine = CreatorGallery.find_by(matrix_id: matrix_id)
      if mine && mine.id != replace&.id
        next "Your Matrix account already has a gallery, #{mine.slug}. Entering the code shows what replacing it with this one would do; confirm there to replace it."
      end

      taken, plan = mine ? take_place_of!(mine, user: user, keep_harmonics: keep_harmonics) : {}
      next taken if taken.is_a?(String)

      update!(matrix_id: matrix_id, user: user, held_since: nil, claim_code_digest: nil, claim_code_expires_at: nil, **taken)
      replacing = ", replacing their gallery #{mine.slug}, whose address it takes" if mine
      ModAction.log("claimed the held gallery #{held_slug} with its claim code#{replacing}: it is #{matrix_id}'s now, with its claim on #{artist_claims.approved.pluck(:tag_name).join(", ")}",
                    :creator_gallery_claim, subject: user, user: user)
      CreatorCanaryAlert.handover!(self)
      CreatorCanaryAlert.replaced!(self, plan) if mine
      nil
    end
  end

  # REPLACING A GALLERY (Horizon q-held-handover, answer (b); coordinator
  # #2230, plan #2232, ruled #2235). What redeeming this held gallery would do
  # to `old`, the account's own: shown on the confirm page before anything
  # changes, and checked again under the locks.
  #
  # Carried over (the creator's work and rights, and other people's access):
  # claims on creator tags and characters, groups with their members, the
  # panel's per-post audiences and named users, blog messages, Tuner
  # channels, claim requests, the canary record, hero-band rows, and the
  # page's address. Replaced: the old page's look and title, its bands of
  # chosen posts, and its view counters.
  HandoverPlan = Struct.new(:address, :carried, :replaced, :counting, :cap, :refusal) do
    def over_cap? = counting.size > cap
  end

  # Who may see a creator's posts, narrowest first. Unset counts as public.
  NARROWEST = %w[private groups public].freeze

  def handover_plan(old, user:)
    harmonics = creator_gallery_harmonics.to_a + old.creator_gallery_harmonics.to_a
    removed = CreatorHarmonicRemoval.covering(harmonics.map(&:url))
    rows = CreatorGalleryHarmonic::LIMITS["rows"]
    own_panel = creator_groups.exists? || CreatorPostAudience.exists?(creator_gallery_id: id) || CreatorUserRule.exists?(creator_gallery_id: id)
    if own_panel
      refusal = "This held gallery has its own audience settings (groups, per-post audiences or named users), which cannot be merged with yours. " \
                "Ask the site owner to clear them, then enter the code again."
    elsif harmonics.size > rows
      refusal = "Together the two galleries have #{harmonics.size} Tuner channels, counting hidden ones, and a gallery keeps #{rows}. " \
                "Remove #{harmonics.size - rows} from your gallery's Tuner, then enter the code again."
    end
    groups = old.creator_groups.to_a
    HandoverPlan.new(
      address: old.slug,
      carried: { claims: old.artist_claims.approved.count, characters: old.character_claims.count, groups: groups.size,
                 members: CreatorGroupMembership.where(creator_group: groups).count, post_audiences: CreatorPostAudience.where(creator_gallery_id: old.id).count,
                 user_rules: CreatorUserRule.where(creator_gallery_id: old.id).count, messages: old.creator_gallery_messages.count,
                 harmonics: old.creator_gallery_harmonics.count },
      replaced: { bands: old.creator_gallery_posts.distinct.count(:band), title: old.title },
      counting: harmonics.select { it.counts?(removed) }, cap: user.perk_value(:creator_harmonic_cap), refusal: refusal,
    )
  end

  # The plan in words, counts only: the confirm page's summary and the
  # creator's canary message, which says "its address" for an address the
  # sender would refuse (`name_address: false`).
  def self.handover_words(plan, name_address: true)
    c = plan.carried
    carried = [
      ["claim on a creator tag", c[:claims]], ["original character", c[:characters]], ["group", c[:groups]], ["group member", c[:members]],
      ["post with its own audience", c[:post_audiences]], ["person you let in or keep out", c[:user_rules]], ["blog message", c[:messages]],
      ["Tuner channel", c[:harmonics]],
    ].reject { _2.zero? }.map { |what, n| "#{n} #{what.pluralize(n)}" }
    gone = ["its look and title", ("#{plan.replaced[:bands]} #{"band".pluralize(plan.replaced[:bands])} of chosen posts" if plan.replaced[:bands].positive?), "its view counts"].compact
    address = name_address ? "the address #{plan.address}" : "its address"
    "Carried over: #{carried.any? ? carried.to_sentence : "nothing else"}, and #{address}. Gone with the old page: #{gone.to_sentence}."
  end

  # How many harmonics this page may show: its owner's, perks included; the
  # default for a page nobody owns.
  def harmonic_cap
    user ? user.perk_value(:creator_harmonic_cap) : UserPerk.default(:creator_harmonic_cap)
  end

  # The MXID a visitor should message; falls back to the owning identity.
  def contact = matrix_contact.presence || matrix_id

  # Who may set this creator's panel -- default, overrides, groups, members,
  # allows and blocks: the booru account linked to the gallery (set from a
  # verified Matrix match, CreatorGalleriesController) or an admin. Never a
  # moderator: moderators see nothing a creator hid (Q2). A banned account
  # writes nothing here, as it writes nothing anywhere (ApplicationPolicy).
  def managed_by?(user)
    return false if user.nil? || user.is_anonymous? || user.is_banned?

    user.is_admin? || (user_id.present? && user.id == user_id)
  end

  # Whether this viewer sees the whole page (operator, 2026-10-24). A public
  # page is open to all. A private one opens to its creator -- the linked
  # account, or the page's verified Matrix identity on the booru's own
  # session (never an API key: CreatorGalleriesController#owner_identity?) --
  # an admin, and the people the creator lets in creator-wide: an allow with
  # no post, which a creator-wide block beats. An allow on one post opens
  # that post, not the page. Everyone else sees its banner and avatar alone.
  def page_open_to?(user, request = CurrentUser.request)
    return true unless page_private?
    return true if managed_by?(user)
    return true if request && !SessionLoader.new(request).has_api_authentication? && FourierIdentity.matches?(request, matrix_id)
    return false if user.nil? || user.is_anonymous? || user.is_banned?

    rules = CreatorUserRule.where(creator_gallery_id: id, user_id: user.id, post_id: nil).pluck(:rule)
    rules.include?(CreatorUserRule::ALLOW) && rules.exclude?(CreatorUserRule::BLOCK)
  end

  # An audience in the creator panel's words (2026-10-09): what the panel,
  # its notices and the post page's "who sees this" all say.
  #
  # @param group_labels [Array<String>] CreatorGroup.label of each group, so
  #   a tier group says every higher tier sees it too (Q3), as enforced
  def self.audience_words(audience, group_labels)
    case audience
    when "public" then "Everyone#{" (plus #{group_labels.to_sentence})" if group_labels.any?}"
    when "groups" then group_labels.any? ? "Members of #{group_labels.to_sentence}" : "Members of my groups, with no group listed"
    when "private" then "Private"
    else "Not chosen yet (acts as Everyone)"
    end
  end

  # The creator default and the groups it includes, in one logged write.
  #
  # @return [Array<String>, nil] the names of the groups now in it; nil when
  #   it already was exactly this (nothing written, nothing logged)
  def set_default_audience!(audience, by:, group_ids: [])
    raise User::PrivilegeError, "Only this creator or an admin can set who sees their posts." unless managed_by?(by)

    ids = CreatorAudienceGroup.refuse!(audience, group_ids)
    transaction do
      next nil if default_audience == audience && CreatorAudienceGroup.current_ids(self, nil) == ids.sort

      update!(default_audience: audience)
      names = CreatorAudienceGroup.replace!(self, nil, audience, group_ids)
      ModAction.log("set the default audience of creator #{handle} to #{audience}#{" (groups: #{names.join(", ")})" if names.any?}",
                    :creator_audience_update, subject: self, user: by, canary: "set your default audience to #{CreatorGallery.audience_words(audience, CreatorCanaryAlert.group_names(names))}")
      names
    end
  end

  private

  def take_place_of!(old, user:, keep_harmonics:)
    old.reload
    plan = handover_plan(old, user: user)
    return plan.refusal if plan.refusal

    keep = Array(keep_harmonics).map(&:to_i).uniq
    if plan.over_cap? && (keep.empty? || keep.size > plan.cap || (keep - plan.counting.map(&:id)).any?)
      return "Together the two galleries have #{plan.counting.size} Tuner channels that show, and your gallery shows #{plan.cap}. " \
             "Choose which #{plan.cap} to keep showing; the others stay as hidden cards you can show again."
    end

    offset = (creator_gallery_harmonics.maximum(:position) || -1) + 1
    # rubocop:disable Rails/SkipsModelValidations -- rows move whole, checked above under both locks: re-validating a claim or a
    # group would judge it against a claimant it already belongs to
    old.creator_gallery_harmonics.each_with_index { |h, i| h.update_columns(creator_gallery_id: id, position: offset + i) }
    CreatorGalleryHarmonic.where(id: plan.counting.map(&:id) - keep).update_all(shown: false) if plan.over_cap?
    [ArtistClaim, CharacterClaim, CreatorGroup, CreatorPostAudience, CreatorUserRule, CreatorClaimRequest, CreatorCanaryAlert, CreatorGalleryMessage, LandingCategory]
      .each { it.where(creator_gallery_id: old.id).update_all(creator_gallery_id: id) }
    # rubocop:enable Rails/SkipsModelValidations
    old.reload.destroy!
    [{
      slug: old.slug,
      default_audience: [old.default_audience, default_audience].compact.min_by { NARROWEST.index(it) },
      page_private: page_private || old.page_private,
      matrix_contact: old.matrix_contact.presence || matrix_contact,
      show_contact: old.show_contact,
      promoted_at: promoted_at || old.promoted_at,
      featured_at: featured_at || old.featured_at,
    }, plan]
  end

  # A group another creator made in this creator's name before the booru
  # knew them (CreatorGroup: the gap the site-wide name index leaves; second
  # repair, 2026-10-09). Closed to requests, so visitors are not drawn to ask
  # the wrong creator, and logged for an admin to settle: dissolving it is
  # the admin's call, through its maker's panel, not a page's side effect.
  # matrix_id is set once, at creation, so this is the one moment to ask.
  def close_groups_named_for_me
    return if held?

    tag = CreatorControl.master_tags(matrix_id).first
    return if tag.nil?

    like = "#{CreatorGroup.sanitize_sql_like(tag)}\\_%"
    named = CreatorGroup.where.not(creator_gallery_id: id).where("name = ? OR name LIKE ?", tag, like).includes(:creator_gallery)
    named.select(&:reads_as_another_creator?).each do |group|
      group.update!(open_to_requests: false)
      ModAction.log("closed creator group #{group.name} to requests: its name reads as creator #{handle}'s, whose page was just made. " \
                    "An admin settles whose it is (dissolve it from #{group.creator_gallery.handle}'s panel, or leave it)",
                    :creator_group_update, subject: group.creator_gallery, user: User.system)
    end
  end

  # A held gallery has no Matrix ID to fall back on: its contact stays empty.
  def default_contact
    self.matrix_contact = matrix_id.to_s if matrix_contact.blank?
  end
end
