# frozen_string_literal: true

require "test_helper"

# THE AFFILIATIONS TRACKER (coordinator #537, design #841): affiliate programs,
# their dated status history, where their links are placed and where each
# placement's disclosure sits, and earnings entered by hand. No account
# credential for any network is stored, ever.
class AffiliateProgramTest < ActiveSupport::TestCase
  setup do
    @admin = create(:admin_user)
    @program = AffiliateProgram.start!(name: "1Password", network: "Commission Junction", by: @admin, on: Date.new(2026, 12, 1))
  end

  context "a program's status" do
    should "start as researching, dated, and keep every change with its date" do
      assert_equal("researching", @program.status)

      @program.record_status!("applied", on: Date.new(2026, 12, 3), by: @admin)
      @program.record_status!("approved", on: Date.new(2026, 12, 9), by: @admin)

      assert_equal("approved", @program.reload.status)
      assert_equal([%w[researching 2026-12-01], %w[applied 2026-12-03], %w[approved 2026-12-09]],
                   @program.history.map { [it.status, it.changed_on.iso8601] })
      assert_equal([@admin.id], @program.history.map(&:recorder_id).uniq)
    end

    should "refuse a status that is not one of the five" do
      assert_raises(ActiveRecord::RecordInvalid) { @program.record_status!("paused", on: Date.current, by: @admin) }
    end

    should "refuse a second program by the same name" do
      assert_raises(ActiveRecord::RecordInvalid) { AffiliateProgram.start!(name: "1password", network: "x", by: @admin, on: Date.current) }
    end
  end

  context "placements" do
    should "be a fault when live with no disclosure, and only then" do
      faulty = @program.placements.create!(location: "booru footer", live: true, disclosure: " ")
      disclosed = @program.placements.create!(location: "Login Help page", live: true, disclosure: "the line above the link")
      draft = @program.placements.create!(location: "help bot reply", live: false)

      assert([faulty.fault?, disclosed.fault?, draft.fault?] == [true, false, false])
      assert_equal(1, @program.fault_count)
    end
  end

  context "earnings" do
    should "total per currency, never across currencies" do
      @program.earnings.create!(period_start: Date.new(2026, 11, 1), period_end: Date.new(2026, 11, 30), amount: "12.50", currency: "USD", recorder: @admin)
      @program.earnings.create!(period_start: Date.new(2026, 12, 1), period_end: Date.new(2026, 12, 31), amount: "7.25", currency: "USD", recorder: @admin)
      @program.earnings.create!(period_start: Date.new(2026, 12, 1), period_end: Date.new(2026, 12, 31), amount: "3", currency: "EUR", recorder: @admin)

      assert_equal({ "EUR" => BigDecimal("3"), "USD" => BigDecimal("19.75") }, @program.totals)
      assert_equal("manual", @program.earnings.first.source)
    end

    should "refuse a currency that is not three capital letters, and a period that ends before it starts" do
      assert_raises(ActiveRecord::RecordInvalid) { @program.earnings.create!(period_start: Date.current, period_end: Date.current, amount: 1, currency: "usd", recorder: @admin) }
      assert_raises(ActiveRecord::RecordInvalid) { @program.earnings.create!(period_start: Date.current, period_end: Date.current - 1, amount: 1, currency: "USD", recorder: @admin) }
    end
  end

  # No column may hold an account credential for a network (#537). A later
  # migration cannot quietly add one: this names the column and the table.
  should "have no column shaped like a credential in any affiliate table" do
    columns = %w[affiliate_programs affiliate_status_changes affiliate_placements affiliate_earnings].flat_map do |table|
      ApplicationRecord.connection.columns(table).map { "#{table}.#{it.name}" }
    end

    assert_operator(columns.size, :>, 20)
    assert_empty(columns.grep(/password|passwd|token|secret|api_?key|credential|login|cookie/i))
  end
end
