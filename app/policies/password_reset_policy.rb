# frozen_string_literal: true

class PasswordResetPolicy < ApplicationPolicy
  # Fork: the Login Help form (LoginHelpRequest), for anyone who cannot sign
  # in to their 41chan account -- signed out, or signed in to a booru account
  # that is not linked to it.
  def show?
    true
  end

  def create?
    true
  end

  # Fork: a Login Help request's review page: moderators read it.
  def review_login_help?
    user.is_moderator?
  end

  # Fork: only an admin approves or denies one.
  def decide_login_help?
    user.is_admin?
  end

  def update?
    user.is_anonymous?
  end

  # Fork: the one-time password link (PasswordReveal) opens for whoever holds
  # it, signed in or not. The token is the whole authority -- whoever holds it
  # could open it signed out anyway -- and showing the password neither signs
  # the viewer in nor touches their session, so refusing a signed-in viewer
  # would protect nothing and strand a person signed in to another account on
  # the same browser. Rate-limited as update is (rate_limit_for_update).
  def reveal?
    true
  end

  # Why a Login Help refusal was refused, and who may do it.
  def denial_message(query)
    case query.to_s
    when "review_login_help?" then "Only moderators and admins can open a Login Help request."
    when "decide_login_help?" then "Only an admin can approve or deny a Login Help request."
    end
  end

  def rate_limit_for_create(**_options)
    { rate: 1.0 / 1.minute, burst: 5 }
  end

  def rate_limit_for_update(**_options)
    { rate: 1.0 / 30.minutes, burst: 50 }
  end
end
