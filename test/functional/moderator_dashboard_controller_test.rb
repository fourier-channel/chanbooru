require "test_helper"

class ModeratorDashboardControllerTest < ActionDispatch::IntegrationTest
  context "The moderator dashboard controller" do
    context "show action" do
      setup do
        @user = create(:user)
        @admin = create(:admin_user)
        @mod_action = create(:mod_action)
        @feedback = create(:user_feedback)
        @wiki_page = as(@user) { create(:wiki_page) }
        @post = as(@user) { create(:post) }
        @note = as(@user) { create(:note, post: @post) }
        @artist = as(@user) { create(:artist) }
        @comment = as(@user) { create(:comment, post: @post) }
        @comment_vote = create(:comment_vote, score: -1, comment: @comment)
      end

      should "render" do
        get_auth moderator_dashboard_path, @admin
        assert_response :success
      end

      # The affiliations panel (coordinator #2588): admin only, beside the
      # Login Help queue. A moderator reaches this page and must not see it.
      context "the affiliations panel" do
        setup do
          @mod = create(:mod_user)
          @program = as(@admin) { AffiliateProgram.start!(name: "Tracked Program", network: "Net", by: @admin, on: Date.new(2026, 12, 1)) }
          @program.placements.create!(location: "footer", disclosure: "", live: true)
        end

        should "be drawn for an admin, with each program's status, faults and a link to the page" do
          get_auth moderator_dashboard_path, @admin
          assert_response :success
          assert_select "#affiliations-panel", text: /Tracked Program/
          assert_select "#affiliations-panel", text: /researching/
          assert_select "#affiliations-panel .affiliate-fault-count", text: /1 fault/
          assert_select "#affiliations-panel a[href='#{admin_affiliations_path}']"
        end

        should "not be drawn for a moderator" do
          get_auth moderator_dashboard_path, @mod
          assert_response :success
          assert_select "#login-help-queue"
          assert_select "#affiliations-panel", count: 0
          assert_no_match(/Tracked Program/, response.body)
        end
      end
    end
  end
end
