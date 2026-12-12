# frozen_string_literal: true

require "test_helper"

# THE HAND LIFT (Developer, 2026-12-12, q-locked-staff (b)). A new account is
# flagged users.age_check_pending, which locks its safe mode on
# (User#safe_mode_locked?) until it is age-checked. Until the age check
# exists, staff may lift that lock by hand: an admin clears the flag on the
# user's admin page, logged as an admin-only mod action, and may put it back.
# The target is (a): once the age check exists, no hand lift.
class SafeModeLockLiftTest < ActionDispatch::IntegrationTest
  setup do
    @admin = create(:admin_user)
    @pending = create(:user, age_check_pending: true)
  end

  context "User#set_age_check_pending!" do
    should "lift and restore the lock with one mod action each, by the admin who asked" do
      assert(@pending.safe_mode_locked?)

      assert_difference("ModAction.count", 1) { @pending.set_age_check_pending!(false, by: @admin) }
      assert_not(@pending.reload.age_check_pending?)
      assert_not(@pending.safe_mode_locked?)
      assert_equal(["user_age_check_lift", @admin.id, @pending.id], [ModAction.last.category, ModAction.last.creator_id, ModAction.last.subject_id])
      assert_includes(ModAction::ADMIN_ONLY_CATEGORIES, :user_age_check_lift)

      @pending.set_age_check_pending!(true, by: @admin)
      assert(@pending.reload.safe_mode_locked?)
      assert_equal("user_age_check_lock", ModAction.last.category)
      assert_includes(ModAction::ADMIN_ONLY_CATEGORIES, :user_age_check_lock)
    end

    should "refuse anyone below admin, writing nothing" do
      assert_no_difference("ModAction.count") do
        assert_raises(User::PrivilegeError) { @pending.set_age_check_pending!(false, by: create(:moderator_user)) }
      end
      assert(@pending.reload.age_check_pending?)
    end

    should "leave a Restricted account locked: the lift clears the age check only" do
      restricted = create(:restricted_user, age_check_pending: true)
      restricted.set_age_check_pending!(false, by: @admin)

      assert(restricted.reload.safe_mode_locked?)
    end
  end

  context "the admin page" do
    should "let an admin lift and restore the lock" do
      put_auth admin_user_path(@pending), @admin, params: { age_check_pending: "0" }

      assert_redirected_to edit_admin_user_path(@pending)
      assert_not(@pending.reload.age_check_pending?)

      put_auth admin_user_path(@pending), @admin, params: { age_check_pending: "1" }

      assert(@pending.reload.age_check_pending?)
    end

    should "refuse a moderator, and write nothing" do
      assert_no_difference("ModAction.count") do
        put_auth admin_user_path(@pending), create(:moderator_user), params: { age_check_pending: "0" }
      end

      assert_response 403
      assert(@pending.reload.age_check_pending?)
    end

    should "draw the control for an admin only, saying which way it stands" do
      get_auth edit_admin_user_path(@pending), @admin
      assert_select "#user-safe-mode-lock", 1
      assert_select "#user-safe-mode-lock", text: /locked until age-checked/
      assert_select "#user-safe-mode-lock input[type=submit][value=?]", "Lift the lock"

      get_auth edit_admin_user_path(@pending), create(:moderator_user)
      assert_select "#user-safe-mode-lock", 0
    end

    should "say a Restricted account stays locked after a lift" do
      restricted = create(:restricted_user)

      get_auth edit_admin_user_path(restricted), @admin
      assert_select "#user-safe-mode-lock", text: /Restricted/
    end
  end

  should "never be lifted from the account's own settings" do
    put_auth user_path(@pending), @pending, params: { user: { age_check_pending: "0", enable_safe_mode: "0" }}

    assert(@pending.reload.age_check_pending?)
    assert(@pending.safe_mode_locked?)
  end
end
