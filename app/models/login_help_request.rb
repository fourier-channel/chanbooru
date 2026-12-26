# frozen_string_literal: true

# A LOGIN HELP request (fourier-auth docs/login-help.md, coordinator #530): a
# person who cannot sign in to their 41chan (Matrix) account asks on the
# booru's /password_reset form; an admin reviews it and approves or denies it;
# on approval fourier-auth issues a one-time link (LoginHelp) that the admin
# sends through the contact the person gave.
#
# WHAT IS KEPT, AND FOR HOW LONG (#prune!, hourly):
#   - the row (account, status, times, deciding admin): one year, the abuse
#     audit. It holds no free text after the contact and note are gone.
#   - contact and note: until 7 days after the decision (an open request
#     expires after 14 days, which is its decision). Never in a log or alert:
#     config/application.rb filters both.
#   - source_digest: an HMAC of the address under a key that changes every UTC
#     day, for the per-source limit; erased after a day. The address itself is
#     never stored.
#
# LIMITS (#ask): per account one open request and three a week; per source
# five a day. Over a limit nothing is kept, and #wait says how long, in words.
# The answer never depends on whether the account exists: the booru does not
# know, and only staff ask fourier-auth.
class LoginHelpRequest < ApplicationRecord
  STATUSES = %w[open approved denied expired].freeze
  # A Matrix localpart, as fourier-auth's USERNAME_RE takes it.
  USERNAME = %r{\A[a-z0-9._=/+-]{1,255}\z}
  OPEN_FOR = 14.days
  ERASE_AFTER = 7.days
  SOURCE_FOR = 1.day
  KEEP_FOR = 1.year
  PER_ACCOUNT_WEEK = 3
  PER_SOURCE_DAY = 5
  TEXT_MAX = 1000

  belongs_to :decider, class_name: "User", optional: true

  validates :username, format: { with: USERNAME, message: "can only hold letters, digits and . _ = - / + (it is the name you sign in with)" }
  validates :status, inclusion: { in: STATUSES }
  validates :contact, :note, length: { maximum: TEXT_MAX }

  scope :waiting, -> { where(status: "open") }

  # The limit this request ran into, in words, or nil.
  attr_reader :wait

  # A request from the form: saved, or returned unsaved with errors or #wait.
  def self.ask(username:, contact:, note:, ip:)
    request = new(username: localpart(username), contact: contact.to_s.strip.presence, note: note.to_s.strip.presence, source_digest: source_digest(ip))
    return request if request.invalid?

    transaction do
      request.limit!
      request.save! if request.wait.nil?
    end
    request
  rescue ActiveRecord::RecordNotUnique
    request.limited!("A request for this account is already waiting for an admin.")
  end

  # "@Name:server" or "Name" -> "name".
  def self.localpart(username)
    username.to_s.strip.delete_prefix("@").split(":").first.to_s.downcase
  end

  # HMAC-SHA256 of the address under today's key (UTC), derived from the
  # app's secret, so a digest matches only within the day it was made.
  def self.source_digest(ip)
    key = Rails.application.key_generator.generate_key("login-help-source:#{Time.now.utc.to_date.iso8601}", 32)
    OpenSSL::HMAC.hexdigest("SHA256", key, ip.to_s)
  end

  # Hourly (PruneLoginHelpRequestsJob): expire, erase and delete by the table
  # above.
  # Bulk writes on purpose: a prune is one statement per rule, and the rows it
  # touches are valid by the table's own constraints.
  # rubocop:disable Rails/SkipsModelValidations
  def self.prune!
    now = Time.zone.now
    where(created_at: ...(now - SOURCE_FOR)).where.not(source_digest: nil).update_all(source_digest: nil)
    waiting.where(created_at: ...(now - OPEN_FOR)).update_all(status: "expired", decided_at: now, updated_at: now)
    where.not(status: "open").where(decided_at: ...(now - ERASE_AFTER)).where("contact IS NOT NULL OR note IS NOT NULL").update_all(contact: nil, note: nil)
    where(created_at: ...(now - KEEP_FOR)).delete_all
  end
  # rubocop:enable Rails/SkipsModelValidations

  def limit!
    week = self.class.where(username: username).where("created_at > ?", 1.week.ago).order(:created_at)
    if week.waiting.exists?
      limited!("A request for this account is already waiting for an admin. It is answered, or it expires, within #{OPEN_FOR.inspect} of being sent.")
    elsif week.count >= PER_ACCOUNT_WEEK
      limited!("This account has been asked for three times this week. You can ask again #{in_about(week.first.created_at + 1.week)}.")
    elsif self.class.where(source_digest: source_digest).count >= PER_SOURCE_DAY
      limited!("There have been five requests today from where you are. You can ask again #{in_about(Time.now.utc.tomorrow.beginning_of_day)}.")
    end
  end

  def limited!(words)
    @wait = words
    self
  end

  def open?
    status == "open"
  end

  # The booru account linked to this Matrix account, if any.
  def booru_account
    User.find_by(matrix_id: "@#{username}:#{Danbooru.config.fourier_matrix_server_name}")
  end

  # Whether approving needs the site Owner: a Login Help link resets the
  # Matrix password, so an approver may not issue one for a booru account at
  # or above their own level. Only the Owner may. Denying stays open to any
  # admin. A Matrix account with no booru account is left to fourier-auth,
  # which refuses its own protected and admin accounts.
  def owner_approves?(approver)
    target = booru_account
    target.present? && target.level >= approver.level && !approver.is_owner?
  end

  # The account's other requests, newest first.
  def earlier
    self.class.where(username: username).where.not(id: id).order(created_at: :desc)
  end

  private

  def in_about(time)
    hours = ((time - Time.zone.now) / 1.hour).ceil
    (hours > 36) ? "in about #{(hours / 24.0).round} days" : "in about #{[hours, 1].max} hour#{"s" if hours != 1}"
  end
end
