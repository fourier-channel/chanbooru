# frozen_string_literal: true

require "test_helper"

# THE FLAG, NOT THE LEVEL (operator, 2026-12-06). Gate 1 -- posts carrying
# Danbooru.config.restricted_tags -- was decided by level (Gold and up); it is
# decided by the account flag users.sees_restricted_posts now
# (User#sees_restricted_posts?). Every account starts without it, whatever its
# level, and only an admin sets or clears it, on the user's admin page.
class RestrictedPostsFlagTest < ActionDispatch::IntegrationTest
  GATED_TAG = "child"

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

    should "never be set from the account's own settings" do
      put_auth user_path(@gold), @gold, params: { user: { sees_restricted_posts: "1" }}

      assert_not(@gold.reload.sees_restricted_posts?)
    end
  end
end
