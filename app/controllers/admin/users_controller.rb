# frozen_string_literal: true

module Admin
  class UsersController < ApplicationController
    def edit
      @user = authorize User.find(params[:id]), :promote?
    end

    # One route for every change made from the edit page, told apart by what
    # the form sends. A password reset is account recovery, which is the
    # admin's alone and only for accounts below moderator
    # (UserPolicy#can_recover_account?); everything else is promote?.
    def update
      @user = authorize User.find(params[:id]), (params[:reset_password].present? ? :can_recover_account? : :promote?)
      return reset_password if params[:reset_password].present?
      return update_perk(params.expect(perk: %i[key value expires_at revoke])) if params[:perk].present?

      @level = params.dig(:user, :level)

      @user.promote_to!(@level, CurrentUser.user)

      redirect_to edit_admin_user_path(@user), notice: "User updated"
    end

    private

    # Account recovery: a new booru password, shown ONCE to the person through
    # a one-time link (PasswordReveal, operator rulings 2026-10-19) -- the
    # reset bin/chanbooru-reset-password runs, called in-process. The admin
    # sees the link and when it expires, never the password; every booru
    # session of the account ends. The page is rendered, not redirected to,
    # so the link exists in this one uncached response and never in a cookie,
    # a URL or a log.
    def reset_password
      @issued = PasswordReveal.new.reset!(@user, by: CurrentUser.user)
      @reveal_link = "#{Danbooru.config.canonical_url}#{edit_password_reset_path(reveal: @issued.token)}"
      response.headers["Cache-Control"] = "no-store"
      render :edit
    rescue PasswordReveal::Error => e
      redirect_to edit_admin_user_path(@user), notice: "Not reset: #{e.message}"
    rescue ActiveRecord::RecordInvalid => e
      redirect_to edit_admin_user_path(@user), notice: "Not reset: #{e.record.errors.full_messages.join("; ")}. Nothing was changed; fix the account and reset again."
    end

    # A perk granted or revoked from the edit page (UserPerk; CREATOR_TUNER.md
    # sec 4.4). UserPerk refuses anyone but an admin, so a moderator who can
    # reach this page gets a 403 here, before the perk is even looked up.
    def update_perk(perk)
      UserPerk.authorize!(CurrentUser.user)
      entry = UserPerk::PERKS[perk[:key]]
      return redirect_to edit_admin_user_path(@user), notice: "Not granted: there is no perk \"#{perk[:key]}\". The perks are: #{UserPerk::PERKS.keys.join(", ")}." if entry.nil?

      notice = if perk[:revoke].present?
        UserPerk.revoke!(@user, perk[:key], by: CurrentUser.user)
        "Revoked: #{entry[:label]} is #{entry[:default]} again."
      else
        ends = perk[:expires_at].presence && Date.iso8601(perk[:expires_at])
        UserPerk.grant!(@user, perk[:key], value: perk[:value], by: CurrentUser.user, expires_at: ends&.in_time_zone)
        "Granted: #{entry[:label]} #{perk[:value]}#{" until #{ends.iso8601}" if ends}."
      end
      redirect_to edit_admin_user_path(@user), notice: notice
    rescue Date::Error
      redirect_to edit_admin_user_path(@user), notice: "Not granted: the end date \"#{perk[:expires_at]}\" is not a date. Pick one with the date picker, or leave it empty for no end."
    rescue ActiveRecord::RecordInvalid => e
      redirect_to edit_admin_user_path(@user), notice: "Not granted: #{e.record.errors.full_messages.join("; ")}."
    end
  end
end
