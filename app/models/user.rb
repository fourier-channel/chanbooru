# frozen_string_literal: true

class User < ApplicationRecord
  # The registration token presented at signup. Virtual: never stored on the
  # user, because it is a fact about how the account was permitted rather than
  # a property of the person. UserPolicy#create? reads it.
  attr_accessor :signup_token

  # The SignupToken this signup presented, if it names a real one. nil for an
  # absent, blank or unknown token -- so a caller asking "may this signup
  # proceed" gets a falsey answer by default rather than by accident.
  def signup_token_record
    @signup_token_record ||= SignupToken.for(signup_token)
  end

  extend Memoist

  class PrivilegeError < StandardError; end

  # One name's line in a gate-1 flag batch (User.restricted_posts_plan).
  RestrictedPostsLine = Data.define(:name, :user, :outcome)

  MAX_BLACKLIST_TAGS = 5_000
  MAX_BLACKLIST_RULES = 5_000
  MIN_PASSWORD_LENGTH = 8

  module Levels
    ANONYMOUS = 0
    RESTRICTED = 10
    MEMBER = 20
    GOLD = 30
    PLATINUM = 31
    BUILDER = 32
    CONTRIBUTOR = 35
    APPROVER = 37
    MODERATOR = 40
    ADMIN = 50
    OWNER = 60
  end

  # Used for `before_action :<role>_only`. Must have a corresponding `is_<role>?` method.
  Roles = Levels.constants.map(&:downcase) + %i[banned]

  BOOLEAN_ATTRIBUTES = %w[
    is_banned
    _unused_has_mail
    receive_email_notifications
    _unused_always_resize_images
    _unused_enable_post_navigation
    new_post_navigation_layout
    enable_private_favorites
    _unused_enable_sequential_post_navigation
    _unused_hide_deleted_posts
    _unused_style_usernames
    _unused_enable_auto_complete
    show_deleted_children
    _unused_has_saved_searches
    _unused_can_approve_posts
    _unused_can_upload_free
    disable_categorized_saved_searches
    _unused_is_super_voter
    disable_tagged_filenames
    _unused_enable_recent_searches
    _unused_disable_cropped_thumbnails
    disable_mobile_gestures
    enable_safe_mode
    enable_desktop_mode
    disable_post_tooltips
    _unused_enable_recommended_posts
    _unused_opt_out_tracking
    _unused_no_flagging
    _unused_no_feedback
    requires_verification
    is_verified
    show_deleted_posts
  ]

  ACTIVE_BOOLEAN_ATTRIBUTES = BOOLEAN_ATTRIBUTES.grep_v(/unused/)

  # Personal preferences that are editable by the user, rather than internal flags. These will be cleared when the user deactivates their account.
  USER_PREFERENCE_BOOLEAN_ATTRIBUTES = ACTIVE_BOOLEAN_ATTRIBUTES - %w[is_banned requires_verification is_verified]

  # The blocklist a new account starts with (the column is upstream's
  # blacklisted_tags; see Blocklist). EMPTY, and the person's own list is the
  # only client-side filter there is (operator, 2026-10-13): the enforced
  # list that used to ride along with it is gone, because server withholding
  # (jail, banish, flag, creator prefix) is the gate. User.anonymous is
  # User.new, so this is also the signed-out default, which the browser then
  # fills from its own storage. Changing it never touches existing accounts.
  DEFAULT_BLACKLIST = ""

  # The largest page any list serves, to anyone (operator, 2026-10-18: "one
  # page size for every list: 200 for full accounts, 20 below"). The ceiling
  # of the per_page preference too. See #listing_per_page_limit.
  MAX_PER_PAGE = 200

  # The number of backup codes to generate for a user.
  MAX_BACKUP_CODES = 3

  # The number of digits in each backup code.
  BACKUP_CODE_LENGTH = 8

  attribute :id
  attribute :created_at
  attribute :updated_at
  attribute :name
  # Config-driven rather than a constant: what a new account is allowed to do is
  # a policy decision (see Danbooru.config.default_user_level). Factories and
  # any caller that sets a level explicitly are unaffected.
  attribute :level, default: -> { Danbooru.config.default_user_level }
  attribute :bcrypt_password_hash
  attribute :inviter_id
  attribute :last_logged_in_at, default: -> { Time.zone.now }
  attribute :last_forum_read_at, default: "1960-01-01 00:00:00"
  attribute :last_ip_addr, :ip_address
  attribute :comment_threshold, default: -8
  attribute :default_image_size, default: "large"
  attribute :favorite_tags
  attribute :blacklisted_tags, default: DEFAULT_BLACKLIST
  attribute :time_zone, default: "Eastern Time (US & Canada)"
  attribute :custom_style
  attribute :post_upload_count, default: 0
  attribute :post_update_count, default: 0
  attribute :note_update_count, default: 0
  attribute :unread_dmail_count, default: 0
  attribute :favorite_count, default: 0
  attribute :per_page, default: 20
  attribute :theme, default: :auto
  attribute :upload_points, default: -> { Danbooru.config.initial_upload_points.to_i }
  attribute :bit_prefs, default: 0
  attribute :is_deleted, default: false
  # Gate 1's flag (Post#hidden_as_gated?): set by an admin alone, never by a
  # level; every account starts without it.
  attribute :sees_restricted_posts, default: false

  has_bit_flags BOOLEAN_ATTRIBUTES, field: "bit_prefs"
  enum :theme, { auto: 0, light: 50, dark: 100 }, suffix: true

  attr_reader :password
  attr_accessor :request # The HTTP request, used during signup.

  normalizes :blacklisted_tags, with: ->(string) { string.to_s.lines.map(&:strip).join("\n").strip }
  normalizes :favorite_tags, with: ->(string) { string.normalize_whitespace.strip }
  normalizes :custom_style, with: ->(string) { string.normalize_whitespace.strip }

  after_initialize :initialize_attributes, if: :new_record?
  validates :blacklisted_tags, visible_string: { allow_empty: true }, length: { maximum: 100_000 }, if: :blacklisted_tags_changed?
  validates :favorite_tags, visible_string: { allow_empty: true }, length: { maximum: 10_000 }, if: :favorite_tags_changed?
  validates :custom_style, visible_string: { allow_empty: true }, length: { maximum: 40_000 }, if: :custom_style_changed?
  # Before the name validators, so a reserved name spends no homeserver call
  # (MatrixUsernameValidator returns early on a name that already has an error).
  validate :name_is_not_pinned, on: :signup
  validates :name, user_name: true, matrix_username: true, on: :create
  validates :password, length: { minimum: MIN_PASSWORD_LENGTH }, if: ->(rec) { rec.new_record? || rec.password.present? }
  validates :default_image_size, inclusion: { in: %w[large original] }
  validates :per_page, inclusion: { in: (1..MAX_PER_PAGE) }
  validates :password, confirmation: { message: "Passwords don't match" }
  validates :comment_threshold, inclusion: { in: (-100..5) }
  validates :level, inclusion: { in: User::Levels.constants.map { |c| User::Levels.const_get(c) }}, if: :level_changed?
  validates :level, exclusion: { in: [User::Levels::ANONYMOUS] }, if: :level_changed?
  validate :validate_enable_private_favorites, on: :update
  validate :validate_blacklisted_tags, if: :blacklisted_tags_changed?
  validate :validate_blocklist_locks, on: :blocklist, if: :blacklisted_tags_changed?
  validate :validate_favorite_tags, if: :favorite_tags_changed?
  validate :validate_custom_css, if: :custom_style_changed?

  before_save :recalculate_upload_points, if: :level_changed?
  before_create :promote_to_owner_if_first_user
  after_create :send_welcome_email
  after_create_commit :login_new_user

  has_many :artist_versions, foreign_key: :updater_id
  has_many :artist_commentary_versions, foreign_key: :updater_id
  has_many :bulk_update_requests
  has_many :comments, foreign_key: :creator_id
  has_many :comment_votes, dependent: :destroy
  has_many :wiki_page_versions, foreign_key: :updater_id
  has_many :feedback, class_name: "UserFeedback", dependent: :destroy
  has_many :forum_post_votes, dependent: :destroy, foreign_key: :creator_id
  has_many :forum_topic_visits, dependent: :destroy
  has_many :visited_forum_topics, through: :forum_topic_visits, source: :forum_topic
  has_many :moderation_reports, as: :model
  has_many :pool_versions, foreign_key: :updater_id
  has_many :posts, foreign_key: "uploader_id"
  has_many :post_appeals, foreign_key: :creator_id
  has_many :post_approvals, dependent: :destroy
  has_many :post_disapprovals, dependent: :destroy
  has_many :post_events, class_name: "PostEvent", foreign_key: :creator_id
  has_many :post_flags, foreign_key: :creator_id
  has_many :post_votes
  has_many :post_versions, foreign_key: :updater_id
  has_many :post_reactions, -> { post }, class_name: "Reaction", foreign_key: :creator_id
  has_many :bans, -> { order("bans.id desc") }
  has_many :received_upgrades, class_name: "UserUpgrade", foreign_key: :recipient_id, dependent: :destroy
  has_many :purchased_upgrades, class_name: "UserUpgrade", foreign_key: :purchaser_id, dependent: :destroy
  has_many :user_events, dependent: :destroy
  has_one :active_ban, -> { active }, class_name: "Ban"
  # Limits raised for this account (UserPerk); honoured by perk_value alone.
  has_many :user_perks, dependent: :destroy
  has_one :email_address, dependent: :destroy
  has_many :api_keys, dependent: :destroy
  has_many :note_versions, foreign_key: "updater_id"
  has_many :dmails, -> { order("dmails.id desc") }, foreign_key: "owner_id"
  has_many :saved_searches
  has_many :forum_topics, foreign_key: "creator_id"
  has_many :forum_posts, -> { order("forum_posts.created_at, forum_posts.id") }, foreign_key: "creator_id"
  has_many :user_name_change_requests, -> { order("user_name_change_requests.created_at desc") }
  has_many :favorite_groups, -> { order(name: :asc) }, foreign_key: :creator_id
  has_many :favorites
  has_many :ip_bans, foreign_key: :creator_id
  has_many :tag_aliases, foreign_key: :creator_id
  has_many :tag_implications, foreign_key: :creator_id
  has_many :uploads, foreign_key: :uploader_id, dependent: :destroy
  has_many :upload_media_assets, dependent: :destroy
  has_many :mod_actions, as: :subject, dependent: :destroy
  has_many :reactions, as: :model, dependent: :destroy
  has_many :site_credentials, foreign_key: :creator_id, dependent: :destroy
  has_many :login_sessions, dependent: :destroy
  belongs_to :inviter, class_name: "User", optional: true

  accepts_nested_attributes_for :email_address, reject_if: :all_blank, allow_destroy: true

  scope :admins, -> { where(level: Levels::ADMIN) }
  scope :banned, -> { bit_prefs_match(:is_banned, true) }

  scope :has_blacklisted_tag, ->(name) { where_regex(:blacklisted_tags, "(^| )[~-]?#{Regexp.escape(name)}( |$)", flags: "ni") }
  scope :has_private_favorites, -> { bit_prefs_match(:enable_private_favorites, true) }
  scope :has_public_favorites,  -> { bit_prefs_match(:enable_private_favorites, false) }

  deletable

  module BanMethods
    def unban!
      update!(is_banned: bans.active.exists?)
    end

    def ban_expired?
      is_banned? && active_ban.blank?
    end
  end

  concerning :NameMethods do
    class_methods do
      def name_to_id(name)
        find_by_name(name).try(:id)
      end

      # Find the user who is currently using this name, or if nobody is, find the user(s) that have used this name in the past.
      def name_or_past_name_matches(name, current_user:)
        users = name_matches(name).load

        if users.one?
          users
        else
          past_name_matches(name, current_user:)
        end
      end

      # Find all users that have ever used this name, past or present.
      def any_name_matches(name, current_user:)
        # A UNION is faster than an OR for this query because the OR results in a full table scan.
        # name_matches(name).or(past_name_matches(name, current_user:))
        where_union(name_matches(name), past_name_matches(name, current_user:))
      end

      def name_matches(name)
        where("lower(name) = ?", normalize_name(name))
      end

      def past_name_matches(name, current_user:)
        where(id: UserNameChangeRequest.visible(current_user).where_iequals(:original_name, normalize_name(name)).select(:user_id))
      end

      def find_by_name_or_email(name_or_email)
        find_by_name(name_or_email) || find_by_email(name_or_email)
      end

      def find_by_name(name)
        name_matches(name).first
      end

      def normalize_name(name)
        name.to_s.downcase.strip.tr(" ", "_").to_s
      end
    end

    def pretty_name
      name.gsub(/([^_])_+(?=[^_])/, "\\1 \\2")
    end
  end

  concerning :ValidationMethods do
    def validate_enable_private_favorites
      if enable_private_favorites_was == false && enable_private_favorites == true && !Pundit.policy!(self, self).can_enable_private_favorites?
        errors.add(:base, "Can't enable privacy mode without a Tester account")
      end
    end

    def validate_blacklisted_tags
      if blacklisted_tags.to_s.lines.size > MAX_BLACKLIST_RULES
        errors.add(:blacklisted_tags, "can't have more than #{MAX_BLACKLIST_RULES} blocks")
      end

      if blacklisted_tags.to_s.split.size > MAX_BLACKLIST_TAGS
        errors.add(:blacklisted_tags, "can't have more than #{MAX_BLACKLIST_TAGS} blocked tags")
      end
    end

    # A locked block leaves the list only after a deliberate unlock: a save
    # on the :blocklist context (the settings page, the header panel) that
    # drops a line which was locked is refused. Removing the marker and the
    # line in one save is refused too -- unlocking is its own step. Not run on
    # other contexts, so resetting a deleted account and rewriting lists on a
    # tag rename are unaffected.
    def validate_blocklist_locks
      kept = Blocklist.parse(blacklisted_tags).map(&:rule)
      Blocklist.parse(blacklisted_tags_was).select(&:locked).reject { |block| kept.include?(block.rule) }.each do |block|
        errors.add(:blacklisted_tags, "can't drop '#{block.rule}': it is locked. To remove it, first delete #{Blocklist::LOCK_MARKER} from the end of its line and save, then remove the line")
      end
    end

    def validate_favorite_tags
      if favorite_tags.to_s.split.size > 1000
        errors.add(:favorite_tags, "can't have more than 1000 favorite tags")
      end
    end

    def name_errors
      UserNameValidator.new(attributes: [:name], skip_uniqueness: true).validate(self)
      errors
    end

    def name_invalid?
      name_errors.present?
    end

    # A signup may not take a name that carries authority (User.pinned_names).
    # Only signups ask -- the :signup context -- because the real accounts are
    # made by the seeds, the console and test factories, in plain :create. Kept
    # out of UserNameValidator on purpose: #name_errors runs that one on
    # existing accounts, and would send the bots to change_name on every page.
    def name_is_not_pinned
      return unless User.normalize_name(name.to_s).in?(User.pinned_names)

      errors.add(:name, "is reserved for the booru accounts that run the jail panel, the posting bots, the coding sessions' board and the system user. Choose another name. If you are setting up that account itself, the site owner renames an existing account onto the name")
    end
  end

  concerning :PasswordMethods do
    included do
      # The token includes a digest of the password salt, so it stops working once the password changes. The token
      # isn't encrypted, so it uses a digest instead of the salt itself.
      generates_token_for :password_reset, expires_in: 30.minutes do
        Digest::SHA256.hexdigest(BCrypt::Password.new(bcrypt_password_hash).salt).first(16)
      end
    end

    def password=(new_password)
      @password = new_password
      self.bcrypt_password_hash = BCrypt::Password.create(hash_password(new_password))
    end

    def request_password_reset!(request)
      with_lock do
        if can_receive_email?(require_verified_email: false)
          UserMailer.with_request(request).password_reset(self).deliver_later
        end

        UserEvent.create_from_request!(self, :password_reset_request, request)
      end
    end

    def reset_password(new_password:, password_confirmation:, verification_code:, request:)
      limit_2fa_attempts! if totp.present?

      # Do this inside a lock so that the same verification code can't be used by two requests at once.
      with_lock do
        totp_verified = totp.blank? || totp.verify(verification_code)

        if is_deleted?
          errors.add(:base, "You can't reset the password of a deleted account")
          false
        elsif !totp_verified && !has_backup_code?(verification_code)
          UserEvent.create_from_request!(self, :totp_failed_reauthenticate, request)
          errors.add(:verification_code, "is incorrect")
          false
        elsif update(password: new_password, password_confirmation: password_confirmation)
          UserEvent.create_from_request!(self, :password_reset, request)
          login_sessions.active.find_each(&:revoke!)
          verify_backup_code!(verification_code) unless totp_verified
          true
        else
          false
        end
      end
    end

    def change_password(current_password:, new_password:, password_confirmation:, verification_code:, request:)
      password_correct = authenticate_password(current_password) || matrix_verified?(request)
      limit_2fa_attempts! if password_correct && totp.present?

      if !password_correct
        UserEvent.create_from_request!(self, :failed_reauthenticate, request)
        errors.add(:current_password, "is incorrect")
        false
      elsif totp.present? && !totp.verify(verification_code)
        UserEvent.create_from_request!(self, :totp_failed_reauthenticate, request)
        errors.add(:verification_code, "is incorrect")
        false
      else
        with_lock do
          success = update(password: new_password, password_confirmation: password_confirmation)
          UserEvent.create_from_request!(self, :password_change, request) if success
          login_sessions.active.where.not(login_id: request.session[:login_id]).find_each(&:revoke!) if success
          success
        end
      end
    end
  end

  concerning :AuthenticationMethods do
    # @return [Array<(User, ApiKey)>, Boolean] Return a (User, ApiKey) pair if the API key is correct, or false if it isn't.
    def authenticate_api_key(key)
      return false if is_deleted?
      api_key = api_keys.find_by(key: key)
      api_key.present? && ActiveSupport::SecurityUtils.secure_compare(api_key.key, key) && [self, api_key]
    end

    # @return [User, Boolean] Return the user if the password is correct, or false if it isn't.
    def authenticate_password(password)
      return false if is_deleted?
      BCrypt::Password.new(bcrypt_password_hash) == hash_password(password) && self
    end

    # Fork: whether this request's verified Matrix identity is the one linked
    # to this account. An account made on a first Matrix visit has a random
    # password nobody was told (MatrixAccount#create), so where the booru asks
    # for the password to confirm it is you -- changing it, deleting the
    # account, reauthenticating -- the Matrix sign-in that made the account
    # answers instead. A second factor is still asked for where one is set.
    #
    # @param request the HTTP request
    # @return [Boolean]
    def matrix_verified?(request)
      !is_deleted? && matrix_id.present? && request.present? && Danbooru.config.matrix_accounts_from_identity? && FourierIdentity.matches?(request, matrix_id)
    end

    def hash_password(password)
      Digest::SHA1.hexdigest("choujin-steiner--#{password}--")
    end
  end

  concerning :LoginVerificationMethods do
    extend Memoist

    # @param ip_addr [Danbooru::IpAddress] The IP address or subnet to check.
    # @return [Boolean] True if this IP address or subnet has been used by this account before.
    def authorized_ip?(ip_addr)
      user_events.authorized.exists?(["ip_addr <<= ?", ip_addr.subnet.to_s])
    end

    # Send the user a login verification email when they try to login from a new location.
    #
    # @param request [ActionDispatch::Request] The HTTP request of the login attempt that triggered this email.
    # @param user_event [UserEvent] The user event that triggered this email.
    def send_login_verification_email!(request, user_event)
      if can_receive_email?(require_verified_email: false)
        UserMailer.with_request(request).login_verification(user_event).deliver_later
      end
    end
  end

  concerning :SockpuppetMethods do
    # @param viewer [User] The user viewing the accounts. Only accounts visible to them are returned.
    # @return [Hash<Symbol, Hash>] A hash of users that share session IDs or IP addresses with this user.
    def sockpuppet_accounts(viewer, limit: 100)
      shared_session_ids = UserEvent.visible(viewer).shared_session_ids_for(self).includes(:user)
      shared_ip_addresses = UserEvent.visible(viewer).shared_ip_addresses_for(self).includes(:user, :ip_geolocation)
      events = (shared_session_ids + shared_ip_addresses).take(limit)
      accounts = { session_ids: {}, ip_addresses: {}, ip_geolocations: {}}

      events.each do |event|
        next if event.user.in?(accounts[:session_ids].values.flatten) || event.user.in?(accounts[:ip_addresses].values.flatten)

        if event.try(:session_id).present?
          accounts[:session_ids][event.session_id] ||= []
          accounts[:session_ids][event.session_id] << event.user
        elsif event.try(:ip_addr).present?
          accounts[:ip_addresses][event.ip_addr.subnet] ||= []
          accounts[:ip_addresses][event.ip_addr.subnet] << event.user
          accounts[:ip_geolocations][event.ip_addr.subnet] = event.ip_geolocation
        end
      end

      accounts
    end
  end

  concerning :TOTPMethods do
    extend Memoist

    # @return [TOTP, nil] Return a 2FA code verifier if the user has 2FA enabled, or nil if 2FA is not enabled.
    memoize def totp
      TOTP.new(totp_secret, username: name) if totp_secret.present?
    end

    # Add a secret to enable 2FA, or delete it to disable 2FA, or change it to use new 2FA codes.
    #
    # @param secret [String] The 16-character base-32 encoded secret.
    # @param request [ActionDispatch::Request] The HTTP request.
    def update_totp_secret!(secret, request:)
      with_lock do
        update!(totp_secret: secret)
        flush_cache # clear memoized totp

        if totp_secret_before_last_save.nil?
          UserEvent.create_from_request!(self, :totp_enable, request)
          generate_backup_codes!(request)
          login_sessions.active.where.not(login_id: request.session[:login_id]).find_each(&:revoke!)
        elsif secret.nil?
          UserEvent.create_from_request!(self, :totp_disable, request)
          update!(backup_codes: nil)
        else
          UserEvent.create_from_request!(self, :totp_update, request)
        end
      end
    end

    # Limit 2FA code attempts per account, so codes can't be brute forced by spreading guesses across many IPs.
    #
    # @raise [RateLimiter::RateLimitError] If the account has made too many attempts.
    def limit_2fa_attempts!
      RateLimiter.build(action: "users:verify_2fa", user: self, rate: 1.0 / 30.minutes, burst: 10).limit!
    end

    # @return [Boolean] True if the user has 2FA enabled.
    def has_2fa?
      totp_secret.present?
    end
  end

  concerning :BackupCodeMethods do
    # Check whether the given backup code is correct. If it is, remove it and generate a new backup code.
    #
    # @param backup_code [String] The backup code to verify.
    # @return [Boolean] True if the code was correct and has been used up, false otherwise.
    def verify_backup_code!(backup_code)
      with_lock do
        next false unless has_backup_code?(backup_code)

        update!(backup_codes: backup_codes.without(backup_code.to_s.strip.to_i) + [generate_backup_code])
        true
      end
    end

    # Return true if the given backup code is correct.
    def has_backup_code?(backup_code)
      return false unless backup_code.to_s.strip.match?(/\A[0-9]+\z/)
      backup_codes.include?(backup_code.to_s.strip.to_i)
    end

    # Generate a new set of backup codes.
    #
    # @param request [ActionDispatch::Request] The HTTP request.
    # @param max_codes [Integer] The number of backup codes to generate.
    # @param length [Integer] The number of digits in each backup code.
    def generate_backup_codes!(request = nil, max_codes: MAX_BACKUP_CODES, length: BACKUP_CODE_LENGTH)
      with_lock do
        update!(backup_codes: max_codes.times.map { generate_backup_code(length) })
        UserEvent.create_from_request!(self, :backup_code_generate, request) if request.present?
      end
    end

    def generate_backup_code(length = BACKUP_CODE_LENGTH)
      SecureRandom.rand(10**length)
    end

    def send_backup_code!(current_user)
      with_lock do
        if backup_codes.blank?
          errors.add(:base, "doesn't have backup codes")
        elsif email_address.blank?
          errors.add(:base, "doesn't have an email address")
        else
          UserMailer.send_backup_code(self).deliver_later
          ModAction.log("sent backup code to user ##{id}", :backup_code_send, subject: self, user: current_user)
        end
      end
    end
  end

  module LevelMethods
    extend ActiveSupport::Concern

    module ClassMethods
      def owner
        User.find_by!(level: Levels::OWNER)
      end

      def system
        User.find_by!(name: Danbooru.config.system_user)
      end

      # The names that carry authority BY NAME, with no level behind them: the
      # jail's accounts (Post.jail_account_names: the release route, the proof
      # of who jailed, and the system user), the quarantine readers, and the
      # creator-prefix editors (TagBanishment.pipeline?, the locked tags), and
      # the sessions' board accounts (BoardAccounts::NAMES, the forum). A
      # free one taken by a signup, a Matrix auto-account or a moderator's
      # rename would hand that authority to whoever took it (boo.122 B). So a
      # signup may not take one (#name_is_not_pinned) and only the site owner
      # renames one on or off an account (UserNameChangeRequest).
      #
      # The editors are read through visibility_config, which keeps the last
      # good list when the live file breaks, so a broken file never 500s every
      # signup and rename.
      def pinned_names
        listed = Post.jail_account_names + Array(Danbooru.config.fourier_quarantine_reader_names) +
                 Array(CreatorPrefixes.visibility_config[:editors]) + [Danbooru.config.system_user] + BoardAccounts::NAMES
        listed.flat_map { |name| name.to_s.split(/[\s,]+/) }.map { |name| User.normalize_name(name) }.compact_blank.uniq
      end

      # The site's own accounts, which gate 1's flag is never set on in a
      # batch (coordinator #602): the quarantine readers, the jail accounts
      # and the system user, read from config. Not the creator-prefix
      # editors, who are people.
      def site_account_names
        listed = Post.jail_account_names + Array(Danbooru.config.fourier_quarantine_reader_names) + [Danbooru.config.system_user]
        listed.flat_map { |name| name.to_s.split(/[\s,]+/) }.map { |name| User.normalize_name(name) }.compact_blank.uniq
      end

      # What a batch would do to each name in `names` (pasted text, split on
      # spaces, commas and newlines; a leading @ is dropped; each name once),
      # writing nothing: :change, :unchanged (already in the requested
      # state), :site_account (refused) or :unknown.
      def restricted_posts_plan(names, on)
        wanted = names.flat_map { |text| text.to_s.split(/[\s,]+/) }.map { |name| normalize_name(name.delete_prefix("@")) }.compact_blank.uniq
        found = where("lower(name) IN (?)", wanted).index_by { |user| user.name.downcase }
        site = site_account_names
        wanted.map do |name|
          user = found[name]
          if site.include?(name)
            outcome = :site_account
          elsif user.nil?
            outcome = :unknown
          elsif user.sees_restricted_posts? == on
            outcome = :unchanged
          else
            outcome = :change
          end
          RestrictedPostsLine.new(name: user&.name || name, user: user, outcome: outcome)
        end
      end

      # The batch: the plan, with each :change line applied through
      # User#set_sees_restricted_posts!, all or none. Returns the plan's lines.
      def set_sees_restricted_posts_for!(names, on, by:)
        raise User::PrivilegeError, "Only an admin can set or clear sees_restricted_posts." unless by.is_admin?

        plan = restricted_posts_plan(names, on)
        transaction { plan.select { |line| line.outcome == :change }.each { |line| line.user.set_sees_restricted_posts!(on, by: by) } }
        plan
      end

      def anonymous
        user = User.new(name: "Anonymous", level: Levels::ANONYMOUS, created_at: Time.zone.now)
        user.freeze.readonly!
        user
      end

      def level_hash
        {
          "Restricted" => Levels::RESTRICTED,
          "Member" => Levels::MEMBER,
          # Shown as Tester (Developer, 2026-12-09); the level, its constant
          # and its perks stay Gold's.
          "Tester" => Levels::GOLD,
          "Platinum" => Levels::PLATINUM,
          "Builder" => Levels::BUILDER,
          "Contributor" => Levels::CONTRIBUTOR,
          "Approver" => Levels::APPROVER,
          "Moderator" => Levels::MODERATOR,
          "Admin" => Levels::ADMIN,
          "Owner" => Levels::OWNER,
        }
      end

      def level_string(value)
        level_hash.key(value)
      end
    end

    def promote_to!(new_level, promoter = CurrentUser.user)
      UserPromotion.new(self, promoter, new_level).promote!
    end

    def promote_to_owner_if_first_user
      return if Rails.env.test?

      if name != Danbooru.config.system_user && !User.exists?(level: Levels::OWNER)
        self.level = Levels::OWNER
      end
    end

    def level_string_was
      level_string(level_was)
    end

    def level_string(value = nil)
      User.level_string(value || level)
    end

    def is_anonymous?
      level == Levels::ANONYMOUS
    end

    def is_restricted?
      level == Levels::RESTRICTED
    end

    # Safe mode is on for this account whatever its own setting says: it is
    # Restricted (Developer, 2026-12-06), or not yet age-checked (2026-12-12,
    # q-member-start-safe-mode). The lock holds at every rank. Until the age
    # check exists an admin may clear age_check_pending by hand
    # (set_age_check_pending!; Developer, 2026-12-12, q-locked-staff (b));
    # once it exists, only a passed check clears it.
    def safe_mode_locked?
      is_restricted? || age_check_pending?
    end

    def is_member?
      level >= Levels::MEMBER
    end

    # Whether deleted posts exist at all, as far as this account is concerned.
    #
    # Separate from show_deleted_posts?, which is a PREFERENCE -- "I would like
    # to see them" -- and cannot be the thing that decides. A preference is set
    # by the person it governs.
    def can_see_deleted_posts?
      level >= Danbooru.config.deleted_post_visibility_level
    end

    # Whether this account may read the server status page. Upstream shows it to
    # everyone; see Danbooru.config.status_page_visibility_level for why this
    # fork does not.
    def can_see_server_status?
      level >= Danbooru.config.status_page_visibility_level
    end

    def is_gold?
      level >= Levels::GOLD
    end

    def is_platinum?
      level >= Levels::PLATINUM
    end

    def is_builder?
      level >= Levels::BUILDER
    end

    def is_contributor?
      level >= Levels::CONTRIBUTOR
    end

    def is_approver?
      level >= Levels::APPROVER
    end

    def is_moderator?
      level >= Levels::MODERATOR
    end

    def is_admin?
      level >= Levels::ADMIN
    end

    def is_owner?
      level >= Levels::OWNER
    end
  end

  concerning :UploadMethods do
    def recalculate_upload_points
      if new_record? && level >= Levels::CONTRIBUTOR
        self.upload_points = Danbooru.config.maximum_upload_points.to_i
      elsif new_record? && level < Levels::CONTRIBUTOR
        self.upload_points = Danbooru.config.initial_upload_points.to_i
      elsif level >= Levels::CONTRIBUTOR && level_was < Levels::CONTRIBUTOR
        self.upload_points = upload_limit.recalculated_upload_points
      elsif level < Levels::CONTRIBUTOR && level_was >= Levels::CONTRIBUTOR
        self.upload_points = upload_limit.recalculated_upload_points
      end
    end
  end

  concerning :EmailMethods do
    class_methods do
      # @param email_address [String] The user's email address.
      def find_by_email(email_address)
        normalized_address = Danbooru::EmailAddress.canonicalize(email_address).to_s
        User.joins(:email_address).find_by(email_address: { normalized_address: normalized_address })
      end
    end

    def can_receive_email?(require_verified_email: true)
      email_address.present? && email_address.is_deliverable? && (email_address.is_verified? || !require_verified_email)
    end
  end

  concerning :BlacklistMethods do
    class_methods do
      def rewrite_blacklists!(old_name, new_name)
        has_blacklisted_tag(old_name).find_each do |user|
          user.with_lock do
            user.rewrite_blacklist(old_name, new_name)
            user.save!(validate: false)
          end
        end
      end
    end

    def rewrite_blacklist(old_name, new_name)
      blacklisted_tags.gsub!(/(?:^| )([-~])?#{Regexp.escape(old_name)}(?: |$)/i) { " #{$1}#{new_name} " }
    end

    # @return [Array<Blocklist::Block>] The blocklist, one block per line,
    #   with each block's lock. Also an API attribute of the person's own
    #   record (UserPolicy#api_attributes), which is how other apps read it.
    def blocklist
      Blocklist.parse(blacklisted_tags)
    end
  end

  module ForumMethods
    def has_forum_been_updated?
      return false unless is_gold?
      max_updated_at = ForumTopic.visible(self).active.maximum(:updated_at)
      return false if max_updated_at.nil?
      return true if last_forum_read_at.nil?
      max_updated_at > last_forum_read_at
    end
  end

  concerning :LimitMethods do
    class_methods do
      def statement_timeout(level)
        if Rails.env.local?
          60_000
        elsif level >= User::Levels::PLATINUM
          9_000
        elsif level == User::Levels::GOLD
          6_000
        else
          3_000
        end
      end

      def page_limit(level)
        if level >= User::Levels::GOLD
          5000
        else
          1000
        end
      end

      # Fork (operator, 2026-10-17): "Unlimited tags for members, yes. Leave
      # anon two." The number of tags does not predict a search's cost -- the
      # mix of tag sizes does (production: 12 common tags 87 ms, 3 tags of
      # mixed sizes 2 s) -- and the statement timeout bounds every search
      # whatever its length. Signed-out viewers and restricted accounts keep 2:
      # the population below full browsing, so the two move together if the
      # threshold does.
      def tag_query_limit(level)
        if level >= Danbooru.config.full_browsing_level.to_i
          Float::INFINITY
        else
          2
        end
      end

      def favorite_group_limit(level)
        if level >= User::Levels::GOLD
          Float::INFINITY
        else
          10
        end
      end

      def max_saved_searches(level)
        if level >= User::Levels::BUILDER
          Float::INFINITY
        elsif level >= User::Levels::GOLD
          1_000
        else
          250
        end
      end

      # regen this amount per second
      def api_regen_multiplier(level)
        if level >= User::Levels::GOLD
          4
        else
          1
        end
      end
    end

    def max_saved_searches
      User.max_saved_searches(level)
    end

    def is_flag_limited?
      post_flags.active.count >= flag_limit
    end

    def flag_limit
      if is_approver?
        Float::INFINITY
      else
        5
      end
    end

    def upload_limit
      @upload_limit ||= UploadLimit.new(self)
    end

    def page_limit
      User.page_limit(level)
    end

    # THE BROWSING TIER, asked of the user (ACCOUNT_LIMITS.md section 1).
    # Operator, 2026-10-17: "If an account has a certain limit on one surface
    # it should have that limit across all surfaces." So these three are the
    # one place the answer lives, derived from level like page_limit and the
    # statement timeout, and every surface asks them: PaginationExtension
    # #paginate for every list, the walkers for "the next post", and each
    # unpaged list at its one source. full_browsing_level and
    # restricted_browsing_per_page are read here and nowhere else.

    # Whether this viewer may browse the archive rather than only see what they
    # are pointed at: use a cursor, a page past the first, or the next post.
    # See Danbooru.config.full_browsing_level for what the restriction is and
    # is not.
    def can_browse_freely?
      level >= Danbooru.config.full_browsing_level.to_i
    end

    # The highest page of ANY list this viewer may reach: one below full
    # browsing (operator, 2026-10-18: "every listing", posts and tags, users,
    # wiki and artists alike).
    def listing_page_limit
      can_browse_freely? ? page_limit : 1
    end

    # The most records a page of any list holds for this viewer: a ceiling,
    # not a default, so it clamps ?limit= too, or the restriction would be one
    # query parameter wide.
    def listing_per_page_limit
      can_browse_freely? ? MAX_PER_PAGE : Danbooru.config.restricted_browsing_per_page.to_i
    end

    # A limit a perk raises (UserPerk), as this account has it now: the
    # largest live grant, never below the default -- and the default alone
    # unless the account is in good standing: a member, not restricted, not
    # deleted, and not banned by its ACTIVE ban (the cached is_banned bit can
    # lag one).
    def perk_value(perk)
      default = UserPerk.default(perk)
      return default unless is_member? && !is_restricted? && !is_deleted? && active_ban.nil?

      [default, *user_perks.active.where(perk: perk.to_s).pluck(:value)].max
    end

    def tag_query_limit
      User.tag_query_limit(level)
    end

    def favorite_group_limit
      User.favorite_group_limit(level)
    end

    def api_regen_multiplier
      User.api_regen_multiplier(level)
    end

    def statement_timeout
      User.statement_timeout(level)
    end
  end

  concerning :CountMethods do
    def wiki_page_version_count
      wiki_page_versions.count
    end

    def artist_version_count
      artist_versions.count
    end

    def artist_commentary_version_count
      artist_commentary_versions.count
    end

    def pool_version_count
      return nil unless PoolVersion.enabled?
      PoolVersion.for_user(id).count
    end

    def forum_post_count
      forum_posts.count
    end

    def comment_count
      comments.visible_for_search(:creator, CurrentUser.user).count
    end

    def commented_posts_count
      comments.visible_for_search(:creator, CurrentUser.user).distinct.count(:post_id)
    end

    def favorite_group_count
      favorite_groups.visible(CurrentUser.user).count
    end

    def appeal_count
      post_appeals.count
    end

    def flag_count
      post_flags.count
    end

    def positive_feedback_count
      feedback.undeleted.positive.count
    end

    def neutral_feedback_count
      feedback.undeleted.neutral.count
    end

    def negative_feedback_count
      feedback.undeleted.negative.count
    end

    def refresh_counts!
      self.class.without_timeout do
        User.where(id: id).update_all(
          post_upload_count: posts.count,
          post_update_count: post_versions.count,
          note_update_count: note_versions.count,
        )
      end
    end
  end

  concerning :CustomCssMethods do
    def custom_css
      CustomCss.new(custom_style)
    end

    def validate_custom_css
      if !custom_css.valid?
        errors.add(:custom_style, "contains a syntax error. Validate it with https://codebeautify.org/cssvalidate")
      end
    end
  end

  concerning :SignupMethods do
    def send_welcome_email
      if request.present? && can_receive_email?(require_verified_email: false)
        UserMailer.with_request(request).welcome_user(self).deliver_later
      end
    end

    def login_new_user
      if request.present?
        SessionLoader.new(request).login_user(self, :user_creation)
      end
    end
  end

  module SearchMethods
    def search(params, current_user)
      params = params.dup
      params[:name_matches] = params.delete(:name) if params[:name].present?

      q = search_attributes(
        params,
        %i[id created_at updated_at name level is_deleted post_upload_count post_update_count
           note_update_count favorite_count posts note_versions artist_commentary_versions post_appeals
           post_approvals artist_versions comments wiki_page_versions feedback forum_topics forum_posts
           forum_post_votes tag_aliases tag_implications bans inviter],
        current_user: current_user,
      )

      if params[:name_matches].present?
        q = q.where_ilike(:name, normalize_name(params[:name_matches]))
      end

      if params[:any_name_matches].present?
        q = q.any_name_matches(params[:any_name_matches], current_user:)
      end

      if params[:name_or_past_name_matches].present?
        q = q.name_or_past_name_matches(params[:name_or_past_name_matches], current_user:)
      end

      if params[:min_level].present?
        q = q.where(level: params[:min_level].to_i..)
      end

      if params[:max_level].present?
        q = q.where(level: ..params[:max_level].to_i)
      end

      if params[:is_banned].present?
        if params[:is_banned].to_s.truthy?
          q = q.bit_prefs_match(:is_banned, true)
        elsif params[:is_banned].to_s.falsy?
          q = q.bit_prefs_match(:is_banned, false)
        end
      end

      if params[:current_user_first].to_s.truthy? && !CurrentUser.is_anonymous?
        q = q.order(Arel.sql("id = #{CurrentUser.id} desc"))
      end

      case params[:order]
      when "name"
        q = q.order(name: :asc)
      when "post_upload_count"
        q = q.order(post_upload_count: :desc)
      when "note_count"
        q = q.order(note_update_count: :desc)
      when "post_update_count"
        q = q.order(post_update_count: :desc)
      else
        q = q.apply_default_order(params)
      end

      q
    end
  end

  include BanMethods
  include LevelMethods
  include ForumMethods
  extend SearchMethods

  def initialize_attributes
    self.new_post_navigation_layout = true
  end

  def dtext_shortlink(**_options)
    "<@#{name}>"
  end

  # Gate 1's flag, set or cleared by an admin (operator, 2026-12-06), with
  # one admin-only mod action. The one way the flag changes: the single
  # toggle on the admin page and the batch (coordinator #602) both call it.
  # Only the flag is written, so an old account whose name predates today's
  # name rules is still flagged.
  def set_sees_restricted_posts!(on, by:)
    raise User::PrivilegeError, "Only an admin can set or clear sees_restricted_posts." unless by.is_admin?

    transaction do
      update_columns(sees_restricted_posts: on, updated_at: Time.zone.now) # rubocop:disable Rails/SkipsModelValidations -- the flag alone; see above
      ModAction.log("#{on ? "set" : "cleared"} sees_restricted_posts for \"#{name}\":#{Routes.user_path(self)}",
                    on ? :user_restricted_posts_set : :user_restricted_posts_clear, subject: self, user: by)
    end
  end

  # The safe mode lock's hand lift (q-locked-staff (b)): an admin clears
  # age_check_pending, or puts it back, on the user's admin page; logged as an
  # admin-only mod action. A Restricted account stays locked by its level.
  def set_age_check_pending!(on, by:)
    raise User::PrivilegeError, "Only an admin can lift or restore the safe mode lock." unless by.is_admin?

    transaction do
      update_columns(age_check_pending: on, updated_at: Time.zone.now) # rubocop:disable Rails/SkipsModelValidations -- the flag alone, as set_sees_restricted_posts!
      ModAction.log("#{on ? "restored" : "lifted"} the safe mode lock for \"#{name}\":#{Routes.user_path(self)}",
                    on ? :user_age_check_lock : :user_age_check_lift, subject: self, user: by)
    end
  end

  def reload(...)
    flush_cache # flush memoize cache
    super
  end

  def self.available_includes
    [:inviter, :bans]
  end

  memoize :name_errors
end
