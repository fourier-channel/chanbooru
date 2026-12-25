# frozen_string_literal: true

class SessionsController < ApplicationController
  respond_to :html

  # The booru login runs in a popup now (operator ruling 2026-09-06), and a
  # popup wants the chrome-free layout for every step of the flow -- the
  # password form, a failed attempt, and the 2FA prompt alike.
  layout -> { popup? ? "blank" : "default" }

  # Not for "Bring back your booru account" (#bring_back_matrix_account): it
  # signs in with no password to guess, only for a viewer whose Matrix sign-in
  # the proxy verified, and its form carries no captcha.
  verify_captcha only: :create, unless: -> { params[:matrix].present? }
  skip_before_action :redirect_if_name_invalid?, only: [:confirm_password, :reauthenticate]

  rescue_from ActiveSupport::MessageVerifier::InvalidSignature do
    redirect_to login_path, notice: "Login expired. Login again to continue", status: 303
  end

  def new
    @session = authorize SessionLoader.new(request)
    @url = params.dig(:session, :url).presence || params[:url].presence || root_path
    # `?popup=1` is read once, here, and then carried by the form's existing
    # `url` field for the rest of the flow. Nothing else has to know.
    @url = login_done_path if params[:popup].present?

    # Fork: "Continue as" / "Create your booru account" on the Matrix panel.
    # Signing out while signed in to Matrix keeps the viewer signed out of the
    # booru (#destroy); this lifts that, and the request it redirects to signs
    # in the Matrix identity's account (SessionLoader#load_matrix_account).
    # An account with two-factor sign-in is not signed in by Matrix alone, so
    # its code is asked here, in place of its password (which is random when
    # the account was made for the Matrix ID, MatrixAccount#create).
    if params[:matrix].present?
      session.delete(:matrix_signed_out)
      matrix_id = FourierIdentity.current(request)
      @user = User.find_by(matrix_id: matrix_id.downcase) if matrix_id.present? && CurrentUser.user.is_anonymous?
      return render :confirm_totp if @user&.totp.present? && @user.matrix_verified?(request)
      return redirect_to @url
    end

    if params[:signed_login_event].present? && @session.authorize_login_event!(params[:signed_login_event])
      notice = "New location verified. Login again to continue"
    end

    load_matrix_sign_in
    respond_with(@session, notice: notice)
  end

  # Verify the user's password and either log them in, or show them the 2FA page if they have 2FA enabled.
  def create
    @session = authorize SessionLoader.new(request)
    @url = params.dig(:session, :url).presence || params[:url].presence || root_path
    return bring_back_matrix_account if params[:matrix].present?

    @user = @session.login(params.dig(:session, :name), params.dig(:session, :password))

    if @user&.totp.present?
      render :confirm_totp
    elsif @user
      link_matrix_account
      redirect_to @url
    else
      load_matrix_sign_in
      render :new, status: 401
    end
  end

  # Ask for the user's password before sensitive actions.
  def confirm_password
    @user = CurrentUser.user
    @session = authorize SessionLoader.new(request)
    @url = params.dig(:session, :url).presence || params[:url].presence || root_path
  end

  # Verify the user's password and 2FA code before sensitive actions.
  def reauthenticate
    @user = CurrentUser.user
    @session = authorize SessionLoader.new(request)
    @url = params.dig(:session, :url).presence || params[:url].presence || root_path

    if @session.reauthenticate(@user, params.dig(:session, :password), params.dig(:session, :verification_code))
      redirect_to @url
    else
      render :confirm_password
    end
  end

  # Verify the user's 2FA code after they log in with their password.
  def verify_totp
    @user = User.find_signed!(params.dig(:totp, :user_id), purpose: "verify_totp/#{session[:session_id]}")
    @url = params.dig(:totp, :url).presence || root_url
    @session = authorize SessionLoader.new(request)

    if @session.verify_totp!(@user, params.dig(:totp, :code))
      link_matrix_account
      redirect_to @url
    else
      @user.totp.errors.add(:code, "is incorrect")
      render :confirm_totp
    end
  end

  def destroy
    @session = authorize SessionLoader.new(request)
    @session.logout(CurrentUser.user)
    # Fork: otherwise the next request would sign the Matrix identity's
    # account straight back in (SessionLoader#load_matrix_account). Set after
    # the logout, which empties the session.
    matrix_id = FourierIdentity.current(request)
    session[:matrix_signed_out] = matrix_id.downcase if matrix_id.present?
    redirect_to root_path, notice: "You are now logged out", status: 303
  end

  # Deprecated (operator ruling 2026-09-06). 404, not 403, and 404 for the same
  # reason a retired section does: a 403 confirms there is a page there.
  def logout
    raise ActiveRecord::RecordNotFound if Danbooru.config.logout_page_retired? && !CurrentUser.user.is_owner?

    @session = authorize SessionLoader.new(request)
    render layout: "blank"
  end

  # The end of a popup login: close the window and let the opener notice. The
  # opener is watching for its own focus event, so there is nothing to post
  # back -- and nothing here depends on the popup and the opener sharing an
  # origin beyond the same-origin they already share.
  #
  # If the window was NOT opened by script, window.close() is a no-op, so the
  # page also says what happened and offers the way back rather than sitting
  # blank forever.
  def done
    skip_authorization
  end

  private

  # Fork: link the account just signed in to the viewer's Matrix ID, when they
  # ticked the box on the login page (MatrixAccount#link_signed_in). Carried
  # through the 2FA step by confirm_totp.
  def link_matrix_account
    matrix_id = FourierIdentity.current(request)
    return unless matrix_id.present? && (params.dig(:session, :link_matrix) || params.dig(:totp, :link_matrix)).to_s.truthy?

    MatrixAccount.new(request, matrix_id).link_signed_in(@user)
  end

  # Fork: "Bring back your booru account" on the login page. An account its
  # owner deleted keeps its Matrix link (UserDeletion#reset_password), and this
  # POST is the one way it comes back: it changes the account, so it carries
  # the forgery check, and no request that merely carries the identity
  # (SessionLoader#load_matrix_account) or link anyone can send (#new is a GET)
  # does it. The request it redirects to signs the account in; one with
  # two-factor sign-in is asked for its code here, as #new asks.
  def bring_back_matrix_account
    load_matrix_sign_in
    @user = @matrix_account&.restore

    if @user.nil?
      flash.now[:notice] = bring_back_refusal
      return render :new, status: 422
    end

    session.delete(:matrix_signed_out)
    return render :confirm_totp if @user.totp.present? && @user.matrix_verified?(request)
    redirect_to @url
  end

  # Why #bring_back_matrix_account brought nothing back, and what to do.
  def bring_back_refusal
    if !CurrentUser.user.is_anonymous?
      "You are signed in to a booru account. Sign out of it first, then choose Bring back your booru account"
    elsif @matrix_account.nil?
      "Log in with your 41chan Matrix ID first, then choose Bring back your booru account"
    elsif @matrix_account.state == "deleted"
      "Your booru account was deactivated by the site staff, so it is not brought back here. If you want it back, ask an administrator in the 41chan chat"
    elsif @matrix_account.state == "returning"
      "Your booru account could not be brought back. Ask an administrator in the 41chan chat: the booru's log names the fix"
    else
      "Your Matrix ID has no deactivated booru account to bring back. Continue from the Matrix panel"
    end
  end

  # Fork: the login page's Matrix panel -- the viewer's Matrix ID and, for a
  # signed-out viewer, the account it has or would have here. Loaded for every
  # render of the page, #new's and #create's after a wrong password, so each
  # interface's page only draws it.
  def load_matrix_sign_in
    @matrix_id = FourierIdentity.current(request)
    @matrix_account = MatrixAccount.new(request, @matrix_id) if @matrix_id && CurrentUser.user.is_anonymous? && Danbooru.config.matrix_accounts_from_identity?
  end

  # A popup login is identified by where it is GOING, not by a flag threaded
  # through two separate forms. /login/done is only ever a popup's destination.
  def popup?
    action_name == "done" || @url.to_s == login_done_path
  end
end
