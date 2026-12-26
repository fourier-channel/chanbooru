# frozen_string_literal: true

class PasswordResetsController < ApplicationController
  respond_to :html, :xml, :json

  verify_captcha only: :create

  # Fork: given `reveal`, edit and update are the one-time password link an
  # administrator sends (PasswordReveal). Nothing they answer may be kept by a
  # cache, and the token in the page's URL may never leave in a Referer. The
  # page sends strict-origin, which keeps the path and query out of every
  # Referer, rather than no-referrer: under no-referrer a browser sends the
  # button's PUT with `Origin: null`, which Rails refuses whenever its origin
  # check is on. The password's own page has no token in its URL and sends no
  # referrer at all.
  before_action(only: %i[edit update], if: -> { params.key?(:reveal) }) do
    no_store
    response.headers["Referrer-Policy"] = (action_name == "edit") ? "strict-origin" : "no-referrer"
  end

  rescue_from PasswordReveal::Unavailable do |exception|
    render_error_page(503, exception, message: "Password links can't be opened right now. Try again in a few minutes.")
  end

  rescue_from ActiveSupport::MessageVerifier::InvalidSignature do
    redirect_to password_reset_path, notice: "Password reset link is invalid or expired. Request a new one.", status: 303
  end

  # Fork: a Login Help refusal says who may (403); the rest is upstream's.
  rescue_from Pundit::NotAuthorizedError do |exception|
    if (message = exception.policy.try(:denial_message, exception.query)).present?
      render_error_page(403, exception, template: "static/access_denied", message: message)
    else
      redirect_to profile_path, notice: "Already logged in"
    end
  end

  # Fork: the Login Help form (LoginHelpRequest; fourier-auth
  # docs/login-help.md, board #542). 41chan keeps no email addresses, so no
  # reset link can be mailed; a person asks here and an admin answers by hand.
  def show
    authorize CurrentUser.user, policy_class: PasswordResetPolicy
    @login_help = LoginHelpRequest.new
  end

  # Show the change password form.
  #
  # Fork: or, given `reveal`, the page the one-time password link opens: whose
  # password it is and a button. It never uses the link up -- link previews and
  # prefetchers GET it too -- and answers a token it does not hold, used,
  # expired, replaced by a later reset or never issued alike, with the same 404.
  #
  # Fork: or, given `login_help`, that request's review page, for moderators
  # and admins: the aids fourier-auth gives (LoginHelp#aids), the booru's own
  # (a linked account, earlier requests), the contact and the note; and, for
  # an admin, Approve and Deny.
  def edit
    if params.key?(:reveal)
      authorize CurrentUser.user, :reveal?, policy_class: PasswordResetPolicy
      @user = PasswordReveal.new.peek(params[:reveal])
      render(@user ? "reveal" : "reveal_gone", status: @user ? :ok : :not_found)
    elsif params.key?(:login_help)
      authorize CurrentUser.user, :review_login_help?, policy_class: PasswordResetPolicy
      no_store
      @login_help = LoginHelpRequest.find(params.expect(:login_help))
      ask_login_help_aids
      render "login_help"
    else
      @user = authorize User.find_by_token_for!(:password_reset, params.dig(:user, :signed_id)), policy_class: PasswordResetPolicy
    end
  end

  # Fork: take a Login Help request, in place of upstream's emailed reset
  # link. The answer is the same whether or not the account exists; over a
  # limit nothing is kept and the answer says how long to wait.
  def create
    authorize CurrentUser.user, policy_class: PasswordResetPolicy
    fields = params.expect(login_help: %i[username contact note])
    @login_help = LoginHelpRequest.ask(username: fields[:username], contact: fields[:contact], note: fields[:note], ip: request.remote_ip)

    if @login_help.errors.any?
      render :show, status: 422
    else
      redirect_to password_reset_path, notice: @login_help.wait || "Your request was sent. An admin reviews each one by hand; if it's approved, they reach you through the contact you gave."
    end
  end

  # Change the user's password.
  def update
    return decide_login_help if params.key?(:login_help)

    # Fork: the one-time password link's button. The password is read and
    # deleted in one step and shown on this page, once. Everything that can
    # refuse -- the format, the rate limit -- is asked first, so a refusal
    # never uses the link up.
    if params.key?(:reveal)
      raise ActionController::UnknownFormat unless request.format.html?

      authorize CurrentUser.user, :reveal?, policy_class: PasswordResetPolicy
      @reveal = PasswordReveal.new.reveal(params[:reveal])
      @user = User.find(@reveal["user_id"]) if @reveal
      render(@reveal ? "revealed" : "reveal_gone", status: @reveal ? :ok : :not_found)
      return
    end

    @user = authorize User.find_by_token_for!(:password_reset, params.dig(:user, :signed_id)), policy_class: PasswordResetPolicy

    success = @user.reset_password(
      new_password: params.dig(:user, :password),
      password_confirmation: params.dig(:user, :password_confirmation),
      verification_code: params.dig(:user, :verification_code),
      request: request,
    )

    if success
      SessionLoader.new(request).login_user(@user, :login)
      notice = "Password updated"
    end

    respond_with(@user, notice: notice)
  end

  private

  # Fork: an admin's Approve or Deny of a Login Help request. Approve asks
  # fourier-auth for the one-time link (LoginHelp#issue) and shows it to this
  # admin once: it is in this response and nowhere else -- not stored, not
  # logged, not cached. The row is locked from the check to the record, so
  # two admins cannot both decide it. A refusal from fourier-auth leaves the
  # request open and shows its fix.
  def decide_login_help
    authorize CurrentUser.user, :decide_login_help?, policy_class: PasswordResetPolicy
    no_store
    response.headers["Referrer-Policy"] = "no-referrer"
    fields = params.expect(login_help: %i[id decision sign_out_all])
    @login_help = LoginHelpRequest.find(fields[:id])

    @login_help.with_lock do
      next render_error_page(409, message: "Login Help request ##{@login_help.id} was already #{@login_help.status}; nothing was changed.") unless @login_help.open?

      case fields[:decision]
      when "approve"
        next render_error_page(403, message: "A Login Help link for an account at or above your own level is the site owner's to approve. Nothing was changed; the request stays open.") if @login_help.owner_approves?(CurrentUser.user)

        sign_out_all = fields[:sign_out_all].to_s == "1"
        @issued = LoginHelp.new.issue(@login_help.username, request_id: @login_help.id, sign_out_all: sign_out_all)
        @login_help.update!(status: "approved", decider: CurrentUser.user, decided_at: Time.zone.now, sign_out_all: sign_out_all, link_expires_at: @issued.expires_at)
        render "login_help_issued"
      when "deny"
        @login_help.update!(status: "denied", decider: CurrentUser.user, decided_at: Time.zone.now)
        redirect_to moderator_dashboard_path(anchor: "login-help-queue"), notice: "Login Help request ##{@login_help.id} denied."
      else
        render_error_page(400, message: 'The decision must be "approve" or "deny".')
      end
    end
  rescue LoginHelp::Failure => e
    @failure = e.message
    ask_login_help_aids
    render "login_help", status: 422
  end

  # What fourier-auth says about the request's account, or why it could not
  # be asked: the review page shows either, never neither.
  def ask_login_help_aids
    @aids = LoginHelp.new.aids(@login_help.username)
  rescue LoginHelp::Failure => e
    @aids_failure = e.message
  end
end
