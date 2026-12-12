# frozen_string_literal: true

module Admin
  class UsersController < ApplicationController
    # The id `restricted` is the batch page for gate 1's flag (coordinator
    # #602), not an account: no account can be found by that id.
    RESTRICTED_BATCH = "restricted"
    # How many accounts a name search on the batch page lists.
    RESTRICTED_FIND_MAX = 200

    def edit
      return restricted_batch if params[:id] == RESTRICTED_BATCH

      @user = authorize User.find(params[:id]), :promote?
    end

    # One route for every change made from the edit page, told apart by what
    # the form sends. A password reset is account recovery, which is the
    # admin's alone and only for accounts below moderator
    # (UserPolicy#can_recover_account?); everything else is promote?.
    def update
      return apply_restricted_batch if params[:id] == RESTRICTED_BATCH

      @user = authorize User.find(params[:id]), (params[:reset_password].present? ? :can_recover_account? : :promote?)
      return reset_password if params[:reset_password].present?
      return update_perk(params.expect(perk: %i[key value expires_at revoke])) if params[:perk].present?
      return update_restricted_posts(params[:sees_restricted_posts]) if params.key?(:sees_restricted_posts)
      return update_age_check(params[:age_check_pending]) if params.key?(:age_check_pending)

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

    # The sees_restricted_posts flag (User#sees_restricted_posts?), set or
    # cleared from the edit page. An admin's alone, whatever the level of
    # either account: a moderator who can reach this page is refused here,
    # before anything is written.
    def update_restricted_posts(value)
      on = value.to_s.truthy?
      @user.set_sees_restricted_posts!(on, by: CurrentUser.user)
      redirect_to edit_admin_user_path(@user), notice: "sees_restricted_posts is #{on ? "on" : "off"}."
    end

    # The safe mode lock's hand lift (User#set_age_check_pending!;
    # q-locked-staff (b)). An admin's alone, refused before anything is
    # written, as the flag above.
    def update_age_check(value)
      on = value.to_s.truthy?
      @user.set_age_check_pending!(on, by: CurrentUser.user)
      redirect_to edit_admin_user_path(@user), notice: on ? "Safe mode is locked until the account is age-checked." : "The safe mode lock is lifted."
    end

    # GATE 1'S FLAG FOR MANY ACCOUNTS (coordinator #602), an admin's alone.
    # GET /admin/users/restricted/edit finds accounts by name pattern and
    # takes pasted names; with names it shows the review: what each name
    # would get, changing nothing. Only the review's own confirm, a PUT to
    # /admin/users/restricted, applies it, through
    # User.set_sees_restricted_posts_for! -- one mod action per account
    # changed, every refusal named on the result.
    def restricted_batch
      admin_for_restricted_batch!
      batch = params.fetch(:restricted, {}).permit(:on, :find, :names_text, names: [])
      @on = batch[:on].to_s.truthy?
      @find = batch[:find].to_s
      @names = Array(batch[:names])
      @names_text = batch[:names_text].to_s
      @found = User.search({ name_matches: @find }, CurrentUser.user).order(:name).limit(RESTRICTED_FIND_MAX) if @find.present?
      @plan = User.restricted_posts_plan(@names + [@names_text], @on) if (@names + [@names_text]).compact_blank.any?
      render :restricted
    end

    # Applies only when `confirm` is the count of accounts the review said
    # would change, and the plan still says so: a PUT without the review's
    # confirm, or after something changed since, shows the review again and
    # changes nothing.
    def apply_restricted_batch
      admin_for_restricted_batch!
      batch = params.expect(restricted: [:on, :names_text, :confirm])
      @on = batch[:on].to_s.truthy?
      @names_text = batch[:names_text].to_s
      @plan = User.restricted_posts_plan([@names_text], @on)
      if batch[:confirm].to_s != @plan.count { |line| line.outcome == :change }.to_s
        flash.now[:notice] = "Nothing was changed: confirm the review below (it may have changed since you opened it)."
        return render :restricted, status: 409
      end

      @result = User.set_sees_restricted_posts_for!([@names_text], @on, by: CurrentUser.user)
      @plan = nil
      render :restricted
    end

    def admin_for_restricted_batch!
      authorize User, :promote?
      raise User::PrivilegeError, "Only an admin can set or clear sees_restricted_posts." unless CurrentUser.user.is_admin?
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
