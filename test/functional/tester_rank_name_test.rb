# frozen_string_literal: true

require "test_helper"

# The Gold rank is shown as "Tester" (Developer, 2026-12-09, Board
# q-tester-level: "it will be Gold for now, so it comes with the upstream
# perks by default. Can we rename the rank to something like Tester?").
# The name changes wherever it is shown; level 30, Levels::GOLD, is_gold? and
# the perks do not.
class TesterRankNameTest < ActionDispatch::IntegrationTest
  setup do
    @tester = create(:gold_user)
  end

  should "name level 30 Tester, and keep the number" do
    assert_equal("Tester", User.level_string(User::Levels::GOLD))
    assert_equal(User::Levels::GOLD, User.level_hash["Tester"])
    assert_not(User.level_hash.key?("Gold"), "the rank is shown as Tester everywhere; fix: User.level_hash")
    assert_equal(30, User::Levels::GOLD)
    assert_equal("Tester", @tester.level_string)
    assert(@tester.is_gold?)
  end

  should "say Tester on the profile and in the user link's class" do
    get_auth user_path(@tester), create(:user)

    assert_response :success
    assert_select "a.user-tester", minimum: 1
    assert_select "a.user-gold", count: 0
    assert_match(/Tester/, response.body)
  end

  should "say Tester in a promotion's log line and the message the account gets" do
    member = create(:user)
    admin = create(:admin_user)
    member.promote_to!(User::Levels::GOLD, admin)

    assert_match(/from Member to Tester/, ModAction.last.description)
    assert_equal("You have been promoted to a Tester level account from Member.", member.feedback.last.body)
  end
end
