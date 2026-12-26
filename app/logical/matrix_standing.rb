# frozen_string_literal: true

# What fourier-auth last said about the Matrix account a booru account is
# linked to, and the door SessionLoader keeps with it. In scope: a matrix_id
# on this homeserver only.
#
# fourier-auth answers op "standing" on its internal Login Help door
# (LoginHelp#standing) with good, locked, deactivated, gone or never-known,
# or unknown when it cannot say. The booru asks in MatrixStandingJob, never
# inside a request, at most once per ASK_EVERY per account (ask_soon), and
# stores the answer on the user (matrix_standing, its confirmed_at, and
# asked_at, stamped whatever came back).
#
# The door, per request (SessionLoader): a stored locked, deactivated or gone
# refuses however old it is -- a cookie login is ended, an API key gets a 403
# with REFUSED's line for the state and its row is left as it is, so a later
# good lets it in again. A cookie login whose request carries the account's
# own verified identity stays: fourier-auth vouched for it just now, a newer
# answer than the stored one. good, never-known and no answer yet let in. Admins
# follow the same rule. Two consequences are accepted:
#   1. The first request after a lock still passes: the door decides on the
#      stored answer, and only then asks fourier-auth again.
#   2. Nothing is refused until the account comes back: a lock is learned on
#      the account's next request, not pushed.
module MatrixStanding
  STATES = %w[good locked deactivated gone never-known].freeze
  REFUSED = {
    "locked" => "This account's Matrix account is locked, so the booru does not accept its API key. " \
                "An admin can lift the lock; the key works again on the next check.",
    "deactivated" => "This account's Matrix account is deactivated, so the booru does not accept its API key. " \
                     "It works again only if the Matrix account is reactivated.",
    "gone" => "This account's Matrix account no longer exists, so the booru does not accept its API key.",
  }.freeze
  ASK_EVERY = 5.minutes
  FOLLOW_UP = 15.seconds
  NO_ANSWER = "fourier-auth op standing did not answer; the stored answer stands. " \
              "Fix: check fourier-auth /healthz mas_standing and the internal door."

  module_function

  def in_scope?(user)
    user.matrix_id.to_s.downcase.end_with?(":#{Danbooru.config.fourier_matrix_server_name}")
  end

  def localpart(user)
    user.matrix_id.delete_prefix("@").split(":").first
  end

  # The line an API key is refused with, or nil when the stored state lets in.
  def refusal(user)
    REFUSED[user.matrix_standing]
  end

  # Enqueue one ask unless one was made in the last ASK_EVERY. The loaded row
  # is read first, so a request that is not due sends no UPDATE. The claim is a
  # single UPDATE, so two requests at once enqueue one job; GoodJob's
  # concurrency key on the job is the backstop.
  def ask_soon(user)
    return unless in_scope?(user)
    return if user.matrix_standing_asked_at&.after?(ASK_EVERY.ago)

    claimed = User.where(id: user.id).where("matrix_standing_asked_at IS NULL OR matrix_standing_asked_at < ?", ASK_EVERY.ago)
                  .update_all(matrix_standing_asked_at: Time.zone.now) == 1 # rubocop:disable Rails/SkipsModelValidations -- the claim alone, in one statement
    MatrixStandingJob.perform_later(user.id) if claimed
  end

  # Ask fourier-auth now and store a state it names. "last-answer" means
  # fourier-auth only remembered it, so ask once more after FOLLOW_UP.
  # unknown, an unnamed state or no answer keeps what is stored.
  def ask!(user, follow_up: false, help: LoginHelp.new)
    said = help.standing(localpart(user))
    if said.standing.in?(STATES)
      store(user, said)
      MatrixStandingJob.set(wait: FOLLOW_UP).perform_later(user.id, follow_up: true) if said.source == "last-answer" && !follow_up
    else
      Rails.logger.warn(NO_ANSWER)
    end
  rescue LoginHelp::Failure
    Rails.logger.warn(NO_ANSWER)
  ensure
    user.update_columns(matrix_standing_asked_at: Time.zone.now) # rubocop:disable Rails/SkipsModelValidations -- the stamp alone
  end

  def store(user, said)
    was_refused = REFUSED.key?(user.matrix_standing)
    refused = REFUSED.key?(said.standing)

    user.transaction do
      user.update_columns(matrix_standing: said.standing, matrix_standing_confirmed_at: said.confirmed_at) # rubocop:disable Rails/SkipsModelValidations -- the answer alone, as set_age_check_pending!
      if refused && !was_refused
        user.login_sessions.active.find_each(&:revoke!)
        ModAction.log("refused \"#{user.name}\":#{Routes.user_path(user)}: Matrix account #{said.standing}", :user_matrix_standing_refused, subject: user, user: User.system)
      elsif was_refused && !refused
        ModAction.log("restored \"#{user.name}\":#{Routes.user_path(user)}: Matrix account #{said.standing}", :user_matrix_standing_restored, subject: user, user: User.system)
      end
    end
  end
end
