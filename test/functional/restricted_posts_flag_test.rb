# frozen_string_literal: true

require "test_helper"

# THE FLAG, NOT THE LEVEL (operator, 2026-12-06). Gate 1 -- posts carrying
# Danbooru.config.restricted_tags -- was decided by level (Gold and up); it is
# decided by the account flag users.sees_restricted_posts now
# (User#sees_restricted_posts?). Every account starts without it, whatever its
# level, and only an admin sets or clears it, on the user's admin page.
class RestrictedPostsFlagTest < ActionDispatch::IntegrationTest
  GATED_TAG = "child"

  def confirm_batch(user, confirm: "1")
    put_auth admin_user_path("restricted"), user, params: { restricted: { on: "1", names_text: @names, confirm: confirm }}
  end

  setup do
    @uploader = create(:user)
    @gated = create(:post, uploader: @uploader, tag_string: "aaaa #{GATED_TAG}", md5: SecureRandom.hex(16))
    @gold = create(:gold_user, matrix_id: "@goldreader:#{Danbooru.config.fourier_matrix_server_name}")
    @flagged = create(:user, sees_restricted_posts: true, matrix_id: "@flagreader:#{Danbooru.config.fourier_matrix_server_name}")
  end

  context "gate 1" do
    should "start every account without the flag, whatever its level" do
      [create(:user), create(:gold_user), create(:moderator_user), create(:admin_user), create(:owner_user), User.anonymous].each do |user|
        assert_not(user.sees_restricted_posts?, "#{user.level_string} started with the flag")
      end
    end

    should "hide a gated post from a Gold account without the flag" do
      assert(@gated.hidden_as_gated?(@gold))
      assert_not(@gated.visible?(@gold))
      assert_not_includes(PostQuery.normalize("aaaa", current_user: @gold).with_implicit_metatags.posts.pluck(:id), @gated.id)
      assert_not_includes(Post.where.not(id: Post.hidden_from(@gold).select(:id)).pluck(:id), @gated.id)
      assert_includes(Tag.hidden_names_for(@gold), GATED_TAG)
    end

    should "show a gated post to a Member with the flag" do
      assert_not(@gated.hidden_as_gated?(@flagged))
      assert(@gated.visible?(@flagged))
      assert_includes(PostQuery.normalize("aaaa", current_user: @flagged).with_implicit_metatags.posts.pluck(:id), @gated.id)
      assert_not_includes(Tag.hidden_names_for(@flagged), GATED_TAG)
    end

    # The image door (fourier-auth's media_door ask) answers through the same
    # post code: hidden for the Gold reader, served to the flagged one.
    should "answer the media door by the flag" do
      ask = ->(user) { MediaDoorAsk.hidden_from_reader("md5:#{@gated.md5}", user.matrix_id).sole[:hidden] }

      assert(ask.call(@gold))
      assert_not(ask.call(@flagged))
    end
  end

  # Jailed posts are not the flag's: the jail withholds them from everyone but
  # the pipeline (TagBanishment.withholds_posts_from?), admins included, and
  # the flag opens nothing there. Withholding is on in production and off in
  # the test environment by default, so it is switched on here.
  context "a jailed post" do
    setup do
      Danbooru.config.stubs(:banished_posts_withheld?).returns(true)
      @jailed = as_the_jail { create(:post, uploader: @uploader, tag_string: "aaaa #{Danbooru.config.troll_jail_tag}", is_deleted: true, md5: SecureRandom.hex(16)) }
      @admin = create(:admin_user, sees_restricted_posts: true, matrix_id: "@flagadmin:#{Danbooru.config.fourier_matrix_server_name}")
    end

    should "stay withheld from a flagged admin, at every door" do
      assert(@jailed.jailed?)
      assert(@jailed.hidden_from?(@admin))
      assert_not_includes(PostQuery.normalize("id:#{@jailed.id} status:any", current_user: @admin).with_implicit_metatags.posts.pluck(:id), @jailed.id)
      assert(MediaDoorAsk.hidden_from_reader("md5:#{@jailed.md5}", @admin.matrix_id).sole[:hidden])

      get_auth post_path(@jailed), @admin
      assert_response 404
    end
  end

  # One rule for every way the flag is set: the single toggle and the batch
  # (coordinator #602) both call User#set_sees_restricted_posts!.
  context "User#set_sees_restricted_posts!" do
    should "set and clear the flag with one mod action each, by the admin who asked" do
      admin = create(:admin_user)

      assert_difference("ModAction.count", 1) { @gold.set_sees_restricted_posts!(true, by: admin) }
      assert(@gold.reload.sees_restricted_posts?)
      assert_equal(["user_restricted_posts_set", admin.id, @gold.id], [ModAction.last.category, ModAction.last.creator_id, ModAction.last.subject_id])

      @gold.set_sees_restricted_posts!(false, by: admin)
      assert_not(@gold.reload.sees_restricted_posts?)
      assert_equal("user_restricted_posts_clear", ModAction.last.category)
    end

    should "refuse anyone below admin, writing nothing" do
      assert_no_difference("ModAction.count") do
        assert_raises(User::PrivilegeError) { @gold.set_sees_restricted_posts!(true, by: create(:moderator_user)) }
      end
      assert_not(@gold.reload.sees_restricted_posts?)
    end
  end

  context "the admin page" do
    should "let an admin set and clear the flag, logged as an admin-only action" do
      admin = create(:admin_user)

      put_auth admin_user_path(@gold), admin, params: { sees_restricted_posts: "1" }

      assert_redirected_to edit_admin_user_path(@gold)
      assert(@gold.reload.sees_restricted_posts?)
      assert_equal("user_restricted_posts_set", ModAction.last.category)
      assert_includes(ModAction::ADMIN_ONLY_CATEGORIES, :user_restricted_posts_set)

      put_auth admin_user_path(@gold), admin, params: { sees_restricted_posts: "0" }

      assert_not(@gold.reload.sees_restricted_posts?)
      assert_equal("user_restricted_posts_clear", ModAction.last.category)
    end

    should "refuse a moderator, and write nothing" do
      moderator = create(:moderator_user)

      assert_no_difference("ModAction.count") do
        put_auth admin_user_path(@gold), moderator, params: { sees_restricted_posts: "1" }
      end

      assert_response 403
      assert_not(@gold.reload.sees_restricted_posts?)
    end

    should "draw the control for an admin only" do
      get_auth edit_admin_user_path(@gold), create(:admin_user)
      assert_select "#user-restricted-posts", 1

      get_auth edit_admin_user_path(@gold), create(:moderator_user)
      assert_select "#user-restricted-posts", 0
    end

    should "link to the batch page for many accounts" do
      get_auth edit_admin_user_path(@gold), create(:admin_user)

      assert_select "#user-restricted-posts a[href=?]", edit_admin_user_path("restricted")
    end

    should "never be set from the account's own settings" do
      put_auth user_path(@gold), @gold, params: { user: { sees_restricted_posts: "1" }}

      assert_not(@gold.reload.sees_restricted_posts?)
    end
  end

  # THE BATCH PAGE (coordinator #602): /admin/users/restricted -- find or
  # paste names, review, confirm. Admin only; nothing changes without the
  # review's confirm.
  context "the batch page" do
    setup do
      @admin = create(:admin_user)
      @site = create(:user).tap { it.update_columns(name: Danbooru.config.fourier_quarantine_reader_names.first) } # rubocop:disable Rails/SkipsModelValidations
      @names = "#{@gold.name} #{@flagged.name} #{@site.name} nobody_has_this"
    end

    should "match the word exactly: a numeric id still reaches the single-user path" do
      put_auth admin_user_path(@gold.id.to_s), @admin, params: { sees_restricted_posts: "1", restricted: { on: "0", names_text: @gold.name, confirm: "1" }}

      assert_redirected_to edit_admin_user_path(@gold)
      assert(@gold.reload.sees_restricted_posts?)
      get_auth edit_admin_user_path(@gold.id.to_s), @admin
      assert_select "#a-edit"
      assert_select "#a-restricted", 0
    end

    should "find accounts by name with a checkbox each" do
      get_auth edit_admin_user_path("restricted"), @admin, params: { restricted: { find: "#{@gold.name[0, 8]}*" }}

      assert_response :success
      assert_select "#restricted-batch-found input[type=checkbox][value=?]", @gold.name
    end

    should "review every name, changing nothing" do
      assert_no_difference("ModAction.count") do
        get_auth edit_admin_user_path("restricted"), @admin, params: { restricted: { on: "1", names_text: @names }}
      end

      assert_response :success
      assert_select "#restricted-batch-review tr[data-outcome=change]", 1
      assert_select "#restricted-batch-review tr[data-outcome=unchanged]", 1
      assert_select "#restricted-batch-review tr[data-outcome=site_account]", text: /refused: a site account/
      assert_select "#restricted-batch-review tr[data-outcome=unknown]", text: /nobody_has_this.*refused: no account/m
      assert_select "#restricted-batch-review input[name='restricted[confirm]'][value='1']"
      assert_not(@gold.reload.sees_restricted_posts?)
    end

    should "apply on the confirm: one mod action per account changed, the site account refused while the rest apply" do
      assert_difference("ModAction.where(category: :user_restricted_posts_set).count", 1) { confirm_batch(@admin) }

      assert_response :success
      assert(@gold.reload.sees_restricted_posts?)
      assert_not(@site.reload.sees_restricted_posts?)
      assert_select "#restricted-batch-result tr[data-outcome=site_account]", 1
      assert_select "#restricted-batch-result tr[data-outcome=unknown]", 1
      assert_select "#restricted-batch-result tr[data-outcome=unchanged]", 1
    end

    should "change nothing without the review's confirm" do
      assert_no_difference("ModAction.count") do
        put_auth admin_user_path("restricted"), @admin, params: { restricted: { on: "1", names_text: @names }}
        confirm_batch(@admin, confirm: "5")
      end

      assert_response 409
      assert_not(@gold.reload.sees_restricted_posts?)
      assert_select "#restricted-batch-review"
    end

    should "refuse a moderator and a member, at the review and at the confirm, writing nothing" do
      [create(:moderator_user), create(:user)].each do |user|
        assert_no_difference("ModAction.count") do
          get_auth edit_admin_user_path("restricted"), user, params: { restricted: { on: "1", names_text: @names }}
          assert_response 403
          confirm_batch(user)
          assert_response 403
        end
      end
      assert_not(@gold.reload.sees_restricted_posts?)
    end
  end
end
