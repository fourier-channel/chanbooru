# frozen_string_literal: true

# Earnings for one period, entered by hand from the network's reports.
# `source` is 'manual' until a pull from the network exists, which needs the
# Developer first: it is a new outside host (coordinator #537).
class AffiliateEarning < ApplicationRecord
  belongs_to :affiliate_program, inverse_of: :earnings
  belongs_to :recorder, class_name: "User", optional: true

  validates :period_start, :period_end, :amount, presence: true
  validates :currency, format: { with: /\A[A-Z]{3}\z/, message: "must be a three-letter code in capitals, like USD" }
  validate :period_in_order

  private

  def period_in_order
    errors.add(:period_end, "is before the period's start") if period_start && period_end && period_end < period_start
  end
end
