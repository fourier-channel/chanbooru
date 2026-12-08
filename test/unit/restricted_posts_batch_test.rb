# frozen_string_literal: true

require "test_helper"

# THE BATCH (coordinator #602): gate 1's flag set or cleared for many accounts
# at once, each through User#set_sees_restricted_posts! (one rule, not two).
# Every name comes back with what happened to it: changed, unchanged (already
# in the requested state), refused as a site account, or unknown. Nothing is
# skipped silently.
class RestrictedPostsBatchTest < ActiveSupport::TestCase
  setup do
    @admin = create(:admin_user)
    @alice = create(:user, name: "alice_batch")
    @bob = create(:user, name: "bob_batch")
    @carol = create(:user, name: "carol_batch", sees_restricted_posts: true)
    # A pinned name is refused at signup, so the site account is renamed into place.
    @site = create(:user).tap { it.update_columns(name: Danbooru.config.fourier_quarantine_reader_names.first) } # rubocop:disable Rails/SkipsModelValidations
  end

  def outcomes(lines)
    lines.to_h { [it.name, it.outcome] }
  end

  context "the plan" do
    should "name every account's outcome, read from a pasted list, and write nothing" do
      lines = nil
      assert_no_difference("ModAction.count") do
        lines = User.restricted_posts_plan(["Alice_Batch, @bob_batch\ncarol_batch  nobody_has_this #{@site.name} alice_batch"], true)
      end

      assert_equal({ "alice_batch" => :change, "bob_batch" => :change, "carol_batch" => :unchanged,
                     "nobody_has_this" => :unknown, @site.name => :site_account }, outcomes(lines))
      assert_not(@alice.reload.sees_restricted_posts?)
    end

    should "refuse every site account: the quarantine readers, the jail accounts and the system user" do
      names = Danbooru.config.fourier_quarantine_reader_names + Post.jail_account_names + [Danbooru.config.system_user]

      assert(User.restricted_posts_plan(names, true).all? { it.outcome == :site_account })
    end
  end

  context "applying it" do
    should "change only the accounts that need it, one mod action each, and refuse a site account while the rest apply" do
      lines = nil
      assert_difference("ModAction.where(category: :user_restricted_posts_set).count", 2) do
        lines = User.set_sees_restricted_posts_for!(%w[alice_batch bob_batch carol_batch] + [@site.name], true, by: @admin)
      end

      assert(@alice.reload.sees_restricted_posts? && @bob.reload.sees_restricted_posts?)
      assert_not(@site.reload.sees_restricted_posts?)
      assert_equal(:site_account, outcomes(lines)[@site.name])
      assert_equal([@admin.id], ModAction.last(2).map(&:creator_id).uniq)
    end

    should "clear as well as set" do
      User.set_sees_restricted_posts_for!(%w[carol_batch alice_batch], false, by: @admin)

      assert_not(@carol.reload.sees_restricted_posts?)
      assert_equal("user_restricted_posts_clear", ModAction.last.category)
    end

    should "refuse a moderator before anything is written" do
      assert_no_difference("ModAction.count") do
        assert_raises(User::PrivilegeError) { User.set_sees_restricted_posts_for!(%w[alice_batch], true, by: create(:moderator_user)) }
      end
      assert_not(@alice.reload.sees_restricted_posts?)
    end
  end
end
