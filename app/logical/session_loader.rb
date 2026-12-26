# frozen_string_literal: true

# Loads the current user from their session cookies or API key. Used by the
# ApplicationController to set the CurrentUser global early during the HTTP
# request cycle.
#
# @see ApplicationController#set_current_user
# @see CurrentUser
class SessionLoader
  include ActiveModel::API

  class AuthenticationFailure < StandardError; end

  attr_reader :session, :request, :ip_address, :params

  # Initialize the session loader.
  # @param request the HTTP request
  def initialize(request)
    @request = request
    @session = request.session
    @ip_address = Danbooru::IpAddress.parse(request.remote_ip)
    @params = request.query_parameters
  end

  # Attempt to log a user in with the given username and password. Records a
  # login attempt event and returns the user if successful.
  # @param name_or_email [String] The user's username or email address.
  # @param password [String] the user's password
  # @return [User, nil] the user if the password was correct, otherwise nil
  # @raise [RateLimiter::RateLimitError] If the account has had too many login attempts.
  def login(name_or_email, password)
    user = User.find_by_name_or_email(name_or_email)

    # Limit attempts per account, to stop password guessing spread across many IPs. Nonexistent accounts are limited
    # by name, so the limit doesn't reveal which accounts exist. The latter is not a real concern for us but it
    # helps slowing down bots that are not aware that our account list is public.
    #
    # The limit applies from every address. Every address this booru sees is a shared proxy edge, so an address the
    # user logged in from before is also one a stranger can send from, and exempting it exempted the stranger. The
    # accepted cost: refused tries still use up the limit, so while a stranger keeps sending wrong passwords (one
    # every few minutes is enough) the owner's right password is refused too; it works again some minutes after the
    # tries stop. Matrix sign-in does not pass through here, so a linked account still signs in that way.
    account_key = user&.cache_key || "login/#{name_or_email.to_s.downcase}"
    RateLimiter.new("sessions:login", [account_key], rate: 1.0 / 5.minutes, burst: 10).limit!

    if user.present? && user.authenticate_password(password)
      # Don't allow approvers or inactive accounts to login from proxies, unless the user has 2FA enabled.
      if (user.is_approver? || user.last_logged_in_at < 6.months.ago) && ip_address.is_proxy? && user.totp.nil?
        UserEvent.create_from_request!(user, :failed_login, request)
        errors.add(:base, "You cannot login from a proxy unless you have 2FA enabled")

        nil
      elsif user.totp.present?
        UserEvent.create_from_request!(user, :totp_login_pending_verification, request)

        user
      # Require email verification for builders without 2FA enabled who are logging in from a new location.
      elsif user.is_builder? && user.can_receive_email?(require_verified_email: false) && !user.authorized_ip?(ip_address)
        user_event = UserEvent.create_from_request!(user, :login_pending_verification, request)
        user.send_login_verification_email!(request, user_event)
        errors.add(:base, "New login location detected. Check your email to continue")

        nil
      else
        login_user(user, :login)
        user
      end
    elsif user.nil?
      errors.add(:base, "Incorrect username or password")
      nil
    else
      UserEvent.create_from_request!(user, :failed_login, request)
      errors.add(:base, "Incorrect username or password")
      nil
    end
  end

  # Authorize a new login location for a user who was sent a login verification email.
  #
  # @param signed_login_event [String] The signed login event from the login verification email.
  # @return [Boolean] True if the location was authorized, false otherwise.
  def authorize_login_event!(signed_login_event)
    user_event = UserEvent.find_signed(signed_login_event, purpose: :login_verification)

    if user_event.present?
      UserEvent.create_from_request!(user_event.user, :login_verification, request)
      true
    else
      errors.add(:base, "Expired link. Please login again")
      false
    end
  end

  # Verify whether a user's 2FA code is correct after they have logged in with their password.
  #
  # @param user [User] The user to authenticate.
  # @param code [String] The user's 6-digit 2FA code, or their 8-digit backup code.
  # @return [Boolean] True if the 2FA code is correct, or false if it's incorrect.
  def verify_totp!(user, code)
    user.limit_2fa_attempts!

    if user.totp.verify(code)
      login_user(user, :totp_login)
      true
    elsif user.verify_backup_code!(code)
      login_user(user, :backup_code_login)
      true
    else
      UserEvent.create_from_request!(user, :totp_failed_login, request)
      false
    end
  end

  # Log a user in and create a new login session.
  #
  # @param user [User] The user to log in.
  # @param event_category [Symbol] The login event (:user_creation, :login, :totp_login, :backup_code_login).
  # @return [LoginSession] The new login session.
  def login_user(user, event_category)
    user.with_lock do
      time = Time.now.utc.inspect

      login_session = LoginSession.create!(user: user, session_id: session[:session_id], last_seen_at: time)
      UserEvent.create_from_request!(user, event_category, request, login_session: login_session)
      user.update!(last_logged_in_at: time, last_ip_addr: request.remote_ip)

      session[:user_id] = user.id
      session[:login_id] = login_session.login_id
      session.delete(:signed_in_by) # set again by load_matrix_account for its own sign-in

      login_session
    end
  end

  # Verify a user's password and 2FA code. Used to confirm a user's password before sensitive actions like adding API
  # keys or changing the user's email.
  #
  # @param user [User] The user to reauthenticate.
  # @param password [String] The user's password.
  # @param verification_code [String] The user's 6-digit 2FA code, or their 8-digit backup code (if they have 2FA enabled).
  def reauthenticate(user, password, verification_code = nil)
    password_correct = user.authenticate_password(password) || user.matrix_verified?(request)
    user.limit_2fa_attempts! if password_correct && user.totp.present?

    if !password_correct # wrong password
      UserEvent.create_from_request!(user, :failed_reauthenticate, request)
      errors.add(:password, "is incorrect")
      false
    elsif user.totp.blank? # right password and user doesn't have 2FA
      UserEvent.create_from_request!(user, :reauthenticate, request)
      session[:last_authenticated_at] = Time.now.utc.inspect
      true
    elsif user.totp.verify(verification_code) # right password and right 2FA code
      UserEvent.create_from_request!(user, :totp_reauthenticate, request)
      session[:last_authenticated_at] = Time.now.utc.inspect
      true
    elsif user.verify_backup_code!(verification_code) # right password and right backup code
      UserEvent.create_from_request!(user, :backup_code_reauthenticate, request)
      session[:last_authenticated_at] = Time.now.utc.inspect
      true
    else # right password and wrong 2FA code or wrong backup code
      UserEvent.create_from_request!(user, :totp_failed_reauthenticate, request)
      errors.add(:verification_code, "is incorrect")
      false
    end
  end

  # Log the current user out. Deletes their session cookie, invalidates their login session, and records a logout event.
  def logout(user)
    return if user.is_anonymous?

    user.with_lock do
      LoginSession.active.where(login_id: session[:login_id]).update_all(status: :logged_out, last_seen_at: Time.now.utc.inspect) if session[:login_id].present?
      UserEvent.create_from_request!(user, :logout, request)

      # The WHOLE session, not three keys out of it (operator ruling
      # 2026-09-06). session.delete leaves every other key in place and hands
      # back a re-signed cookie carrying the same session -- so anything else
      # riding in there (panel state, flashes, a half-finished 2FA step)
      # survived a logout, and the only thing that had really happened was that
      # three ids were missing. reset_session issues a brand new empty session,
      # which is what "log out" is supposed to mean.
      #
      # Read session[:login_id] BEFORE this line, not after: the LoginSession
      # update above needs it, and after the reset it is gone.
      request.reset_session
    end
  end

  # Sets the current user. Runs on each HTTP request. The user is set based on
  # their API key, their session cookie, or the signed user id param (used when
  # resetting a password from an magic email link)
  #
  # Also performs post-load actions, including updating the user's last login
  # timestamp, their last used IP, their timezone, their database timeout,
  # whether safe mode is enabled, their session cookie, and unbanning banned
  # users if their ban is expired.
  #
  # @see ApplicationController#set_current_user
  # @see CurrentUser
  def load
    CurrentUser.user = User.anonymous

    if has_api_authentication?
      load_session_for_api
    elsif session[:user_id]
      load_session_user
    end

    load_matrix_account if !has_api_authentication? && Danbooru.config.matrix_accounts_from_identity?

    set_statement_timeout
    update_last_logged_in_at
    update_last_ip_addr
    set_time_zone
    set_safe_mode
    set_save_data_mode
    initialize_session_cookies
    CurrentUser.user.unban! if CurrentUser.user.ban_expired?
  ensure
    DanbooruLogger.add_session_attributes(request, session, CurrentUser.user)
  end

  # @return [Boolean] true if the current request has an API key
  def has_api_authentication?
    request.authorization.present? || params.key?(:login) || params.key?(:api_key)
  end

  private

  def set_statement_timeout
    timeout = CurrentUser.user.statement_timeout
    ActiveRecord::Base.connection.execute("SET statement_timeout = #{timeout}")
  end

  # Sets the current API user based on either the `login` + `api_key` URL params,
  # or HTTP Basic Auth.
  def load_session_for_api
    # Don't allow API keys in HTML requests. Otherwise an attacker could send someone a link that logs them in as the
    # attacker, and turn self-XSS in the attacker's own account into XSS against the victim.
    if !request.format.symbol.in?([:json, :xml, :atom])
      raise AuthenticationFailure, "API keys can only be used in JSON, XML, or Atom requests"
    elsif request.authorization
      authenticate_basic_auth
    elsif params[:login].present? && params[:api_key].present?
      authenticate_api_key(params[:login], params[:api_key])
    else
      raise AuthenticationFailure, "Missing `login` or `api_key`"
    end
  end

  # Sets the current API user based on the HTTP Basic Auth params.
  def authenticate_basic_auth
    credentials = ::Base64.decode64(request.authorization.split(" ", 2).last || "")
    login, api_key = credentials.split(":", 2)
    DanbooruLogger.add_attributes("param", login: login)
    authenticate_api_key(login, api_key)
  end

  # Sets the current user if their API key is valid.
  # @param name [String] the user name
  # @param key [String] the API key
  # @raise AuthenticationFailure if the API key is invalid
  # @raise User::PrivilegeError if the API key doesn't have the required
  #   permissions for this endpoint
  def authenticate_api_key(name, key)
    user, api_key = User.find_by_name(name)&.authenticate_api_key(key)
    raise AuthenticationFailure, "Invalid API key" if user.blank?

    # A Matrix account that is locked, deactivated or gone: the key is refused
    # with the state's line and its row is left untouched (no use counted), so
    # a later good answer lets the same key in again (MatrixStanding).
    refusal = matrix_standing_refusal(user)
    raise User::PrivilegeError, refusal if refusal

    update_api_key(api_key)
    raise User::PrivilegeError if !api_key.has_permission?(request.remote_ip, request.params[:controller], request.params[:action])
    CurrentUser.user = user
  end

  # Set the current user based on the `user_id` session cookie.
  def load_session_user
    user = User.find_by_id(session[:user_id])
    return if user.nil?

    login_session = user.login_sessions.active.find_by(login_id: session[:login_id])

    # A cookie whose login is not one of this user's active logins is over --
    # logged out, revoked by a password change or reset (PasswordReveal
    # included), by enabling 2FA or by an account deletion, or a cookie from
    # before login sessions, which has none. The cookie store keeps the whole
    # session in the cookie, so a copy taken before the logout or the reset
    # would otherwise go on working. Fork: the cookie's WHOLE session is
    # emptied, as logout empties it (upstream deletes the three login keys);
    # the row keeps saying how it ended.
    if login_session.nil?
      request.reset_session
    elsif user.is_deleted?
      logout(user)
    elsif matrix_standing_refusal(user) && FourierIdentity.current(request)&.downcase != user.matrix_id.downcase
      # The Matrix account is locked, deactivated or gone: this booru login
      # ends as a revoked one, and the request goes on signed out. Unless the
      # request carries the account's own verified identity: fourier-auth has
      # just vouched for it (a lock MAS lifted inside ASK_EVERY), a newer
      # answer than the stored one, so the login stays while the job asks.
      # No identity, or another one, is refused. An API key never stands for
      # the identity, so the key door (authenticate_api_key) does not look.
      login_session.revoke!
      request.reset_session
    else
      CurrentUser.user = user
      login_session.update!(last_seen_at: Time.zone.now) if !login_session.last_seen_at&.after?(1.hour.ago)
    end
  end

  # Fork: the booru account of the viewer's verified Matrix identity, made and
  # signed in on the first request that carries one (MatrixAccount).
  #
  # - Signed in to the account linked to this identity: nothing to do.
  # - Signed in to an account linked to ANOTHER identity: someone else signed
  #   in to Matrix in this browser, so that session ends and this identity's
  #   account takes its place.
  # - Signed in to an unlinked account: it stays signed in and unlinked; it is
  #   linked only when its owner asks, signing in (SessionsController#create).
  # - Signed out: the linked account is signed in, or made and signed in --
  #   unless the viewer signed out of it while signed in to Matrix
  #   (SessionsController#destroy), which this respects until they ask to
  #   continue from the login page, or the account has two-factor sign-in: its
  #   owner asked for a second factor, and a Matrix sign-in is only one, so
  #   continuing asks for the code (SessionsController#new).
  # - Signed out, and the linked account deleted: the viewer stays signed out,
  #   from every browser, and no account is made. One its owner deleted comes
  #   back only when they ask for it on the login page, a POST
  #   (SessionsController#create): a request that merely carries the identity
  #   -- Technetium still open on another device -- must not undo a deletion.
  #
  # No identity changes nothing: a booru session outlives a Matrix sign-out.
  def load_matrix_account
    matrix_id = FourierIdentity.current(request)&.downcase
    return if matrix_id.blank?

    user = CurrentUser.user

    if !user.is_anonymous? && user.matrix_id.present? && user.matrix_id != matrix_id
      logout(user)
      user = CurrentUser.user = User.anonymous
    end

    if user.is_anonymous? && session[:matrix_signed_out] != matrix_id
      account = MatrixAccount.new(request, matrix_id)
      found = account.linked_user || account.create
      return if found.nil? || found.is_deleted? || found.totp.present?

      # A new account is signed in as it is saved (User, on create), so the
      # session can name it already; either way this sign-in is the identity's.
      login_user(found, :login) unless session[:user_id] == found.id
      session[:signed_in_by] = "matrix"
      CurrentUser.user = found
    end
  end

  def update_last_logged_in_at
    return if CurrentUser.is_anonymous?
    return if CurrentUser.last_logged_in_at && CurrentUser.last_logged_in_at > 1.hour.ago
    CurrentUser.user.update_attribute(:last_logged_in_at, Time.now)
  end

  def update_last_ip_addr
    return if CurrentUser.is_anonymous?
    return if CurrentUser.user.last_ip_addr == @request.remote_ip
    CurrentUser.user.update_attribute(:last_ip_addr, @request.remote_ip)
  end

  # The door MatrixStanding keeps, for an account linked to a Matrix account
  # on this homeserver: decide on the STORED answer (a refusing state refuses
  # however old it is), then ask fourier-auth again in a job if the answer is
  # due. Never asked inline. Admins follow the same rule. Accepted: the first
  # request after a lock still passes (the stored answer was good), and a
  # lock is acted on only when the account comes back.
  # @return [String, nil] the refusal's line, or nil to let the user in
  def matrix_standing_refusal(user)
    return unless MatrixStanding.in_scope?(user)

    refusal = MatrixStanding.refusal(user)
    MatrixStanding.ask_soon(user)
    refusal
  end

  def update_api_key(api_key)
    api_key.increment!(:uses, touch: :last_used_at)
    api_key.update!(last_ip_address: request.remote_ip)
  end

  def set_time_zone
    Time.zone = CurrentUser.user.time_zone
  end

  # An account whose safe mode is locked (User#safe_mode_locked?: Restricted,
  # or not yet age-checked) always browses in safe mode, whatever its own
  # setting says (Developer, 2026-12-06 and 2026-12-12); the setting's toggle
  # is locked for it.
  def set_safe_mode
    safe_mode = request.host.in?(Danbooru.config.safe_mode_hostnames) || params[:safe_mode].to_s.truthy? || CurrentUser.user.enable_safe_mode? || CurrentUser.user.safe_mode_locked? || accountless_safe_mode?
    CurrentUser.safe_mode = safe_mode
  end

  # A viewer with no booru account browses in safe mode, which withholds
  # Questionable and Explicit (Developer, 2026-12-12, q-safe-mode-signed-out
  # (a)): signed out, under the default-deny rule; and with a verified Matrix
  # identity, whether or not that rule is on. An identity is signed in to its own account on its first request
  # (load_matrix_account); one left without an account (its name refused or
  # taken, its account deleted or deactivated, a two-factor code still owed)
  # has no level to leave safe mode with, and the default-deny rule
  # changes nothing for a Matrix-signed viewer. fourier-auth asks about a
  # Matrix reader by their Matrix id instead (MediaDoorAsk), never through
  # this. Published pages are sampling's, never served from here, and unchanged.
  def accountless_safe_mode?
    return false if MembersOnly.member?(CurrentUser.user)

    MembersOnly.default_deny? || FourierIdentity.current(request).present?
  end

  # https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/Save-Data
  # https://www.keycdn.com/blog/save-data
  def set_save_data_mode
    save_data = params[:save_data].presence || request.cookies[:save_data].presence || request.headers["Save-Data"].presence || "false"
    CurrentUser.save_data = save_data.truthy?
  end

  # Fork (coordinator #997, 2026-12-09): a session the booru signed in from a
  # verified Matrix identity (#load_matrix_account, the way Technetium's booru
  # frame signs in) ends with the browser -- a cookie with no expiry, kept in
  # memory and never written to the browser's cookie store. Every request that
  # carries the identity signs it in again, so closing the browser loses
  # nothing. Any other session (a password or two-factor sign-in, a signup,
  # a password reset, a signed-out visitor) keeps upstream's 20 years, and a
  # password session is never shortened by a later request with the identity.
  def initialize_session_cookies
    session.options[:expire_after] = (session[:signed_in_by] == "matrix") ? nil : 20.years
    session[:started_at] ||= Time.now.utc.inspect
  end
end
