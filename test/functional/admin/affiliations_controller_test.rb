require "test_helper"

# The affiliations tracker (coordinator #537, design #841, route #2588): one
# page, one GET and one PATCH, admin only to read and to edit. Each change is
# told apart by what the form sends, like Admin::UsersController#update.
class Admin::AffiliationsControllerTest < ActionDispatch::IntegrationTest
  context "the affiliations page" do
    setup do
      @admin = create(:admin_user)
      @mod = create(:mod_user)
      @user = create(:user)
      @program = as(@admin) { AffiliateProgram.start!(name: "Tracked Program", network: "Some Network", by: @admin, on: Date.new(2026, 12, 1)) }
    end

    context "refuses everyone but an admin" do
      should "refuse a moderator, a member and an anonymous visitor to read" do
        [@mod, @user].each do |viewer|
          get_auth admin_affiliations_path, viewer
          assert_response 403, "#{viewer.name} read the page"
        end
        get admin_affiliations_path
        assert_response 403
      end

      should "refuse a moderator, a member and an anonymous visitor to edit" do
        [@mod, @user].each do |viewer|
          put_auth admin_affiliations_path, viewer, params: { program: { name: "Sneaked In", network: "X" }}
          assert_response 403, "#{viewer.name} edited the page"
        end
        put admin_affiliations_path, params: { program: { name: "Sneaked In", network: "X" }}
        assert_response 403
        assert_not AffiliateProgram.exists?(name: "Sneaked In")
      end
    end

    should "draw each program with its status for an admin" do
      get_auth admin_affiliations_path, @admin
      assert_response :success
      assert_select "#affiliate-program-#{@program.id}", text: /Tracked Program/
      assert_select "#affiliate-program-#{@program.id} .affiliate-status", text: "researching"
    end

    should "start a new program as researching, recorded by the admin" do
      put_auth admin_affiliations_path, @admin, params: { program: { name: "New Program", network: "Net", notes: "looked at it" }}
      assert_redirected_to admin_affiliations_path
      program = AffiliateProgram.find_by!(name: "New Program")
      assert_equal "researching", program.status
      assert_equal @admin, program.history.last.recorder
      assert_equal "looked at it", program.notes
    end

    should "edit a program's name, network and notes" do
      put_auth admin_affiliations_path, @admin, params: { program: { id: @program.id, name: "Renamed", network: "Other", notes: "n" }}
      assert_redirected_to admin_affiliations_path
      assert_equal ["Renamed", "Other", "n"], @program.reload.then { [it.name, it.network, it.notes] }
    end

    should "refuse a program whose name is taken, keeping what was typed" do
      put_auth admin_affiliations_path, @admin, params: { program: { name: "tracked program", network: "Net" }}
      assert_response 422
      assert_equal 1, AffiliateProgram.count
      assert_match(/already a program here/, flash[:notice])
    end

    should "record a dated status change, keeping the history" do
      put_auth admin_affiliations_path, @admin, params: { status_change: { program_id: @program.id, status: "applied", changed_on: "2026-12-10" }}
      assert_redirected_to admin_affiliations_path
      assert_equal %w[researching applied], @program.reload.history.map(&:status)
      assert_equal Date.new(2026, 12, 10), @program.history.last.changed_on
      assert_equal @admin, @program.history.last.recorder

      get_auth admin_affiliations_path, @admin
      assert_select "#affiliate-program-#{@program.id} .affiliate-status", text: "applied"
      assert_select "#affiliate-program-#{@program.id} .affiliate-history li", count: 2
    end

    should "refuse a status that is not one of the statuses" do
      put_auth admin_affiliations_path, @admin, params: { status_change: { program_id: @program.id, status: "paid", changed_on: "2026-12-10" }}
      assert_response 422
      assert_equal %w[researching], @program.reload.history.map(&:status)
    end

    should "show a live placement with no disclosure as a fault" do
      put_auth admin_affiliations_path, @admin, params: { placement: { program_id: @program.id, location: "the front page footer", disclosure: "", live: "1" }}
      assert_redirected_to admin_affiliations_path
      placement = @program.placements.sole
      assert placement.fault?

      get_auth admin_affiliations_path, @admin
      assert_select "#affiliate-placement-#{placement.id}.affiliate-fault"
      assert_select "#affiliate-program-#{@program.id} .affiliate-fault-count", text: /1 fault/
    end

    should "edit a placement's disclosure, clearing its fault" do
      placement = @program.placements.create!(location: "footer", disclosure: "", live: true)
      put_auth admin_affiliations_path, @admin, params: { placement: { program_id: @program.id, id: placement.id, location: "footer", disclosure: "We earn from this link.", live: "1" }}
      assert_redirected_to admin_affiliations_path
      assert_not placement.reload.fault?
    end

    should "remove a placement" do
      placement = @program.placements.create!(location: "footer", disclosure: "d", live: false)
      put_auth admin_affiliations_path, @admin, params: { remove_placement: placement.id }
      assert_redirected_to admin_affiliations_path
      assert_not AffiliatePlacement.exists?(placement.id)
    end

    should "total earnings per currency, never adding two currencies" do
      [["2026-11-01", "2026-11-30", "10.50", "USD"], ["2026-12-01", "2026-12-31", "4.25", "USD"], ["2026-12-01", "2026-12-31", "7.00", "EUR"]].each do |start, finish, amount, currency|
        put_auth admin_affiliations_path, @admin, params: { earning: { program_id: @program.id, period_start: start, period_end: finish, amount: amount, currency: currency }}
        assert_redirected_to admin_affiliations_path
      end
      assert_equal({ "EUR" => BigDecimal("7.00"), "USD" => BigDecimal("14.75") }, @program.reload.totals)
      assert_equal [@admin], @program.earnings.map(&:recorder).uniq

      get_auth admin_affiliations_path, @admin
      assert_select "#affiliate-program-#{@program.id} .affiliate-total", count: 2
      assert_select "#affiliate-program-#{@program.id} .affiliate-total", text: /14\.75 USD/
      assert_select "#affiliate-program-#{@program.id} .affiliate-total", text: /7\.00 EUR/
    end

    should "refuse an earning whose period ends before it starts" do
      put_auth admin_affiliations_path, @admin, params: { earning: { program_id: @program.id, period_start: "2026-12-31", period_end: "2026-12-01", amount: "1", currency: "USD" }}
      assert_response 422
      assert_empty @program.earnings.reload
      assert_match(/before the period's start/, flash[:notice])
    end

    should "remove an earning" do
      earning = @program.earnings.create!(period_start: Date.new(2026, 12, 1), period_end: Date.new(2026, 12, 31), amount: 1, currency: "USD", recorder: @admin)
      put_auth admin_affiliations_path, @admin, params: { remove_earning: earning.id }
      assert_redirected_to admin_affiliations_path
      assert_not AffiliateEarning.exists?(earning.id)
    end

    should "answer an unknown program with 404, writing nothing" do
      put_auth admin_affiliations_path, @admin, params: { status_change: { program_id: 0, status: "applied", changed_on: "2026-12-10" }}
      assert_response 404
      assert_equal 1, AffiliateStatusChange.count
    end
  end
end
