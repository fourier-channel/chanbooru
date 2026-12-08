# frozen_string_literal: true

# An affiliate program the site takes part in, or is looking at (coordinator
# #537, design #841). Its status is the latest of its dated status changes, so
# the history is the record of every change. Admin only, to read and to edit.
# Holds no account credential for the network, ever.
class AffiliateProgram < ApplicationRecord
  STATUSES = %w[researching applied approved live ended].freeze

  has_many :history, -> { order(:changed_on, :id) }, class_name: "AffiliateStatusChange", inverse_of: :affiliate_program, dependent: :delete_all
  has_many :placements, -> { order(:id) }, class_name: "AffiliatePlacement", inverse_of: :affiliate_program, dependent: :delete_all
  has_many :earnings, -> { order(:period_start, :id) }, class_name: "AffiliateEarning", inverse_of: :affiliate_program, dependent: :delete_all

  normalizes :name, :network, :notes, with: ->(text) { text.to_s.strip }
  validates :name, presence: true, length: { maximum: 200 }
  validates :network, :notes, length: { maximum: 2000 }
  validate :name_is_new

  # A new program, researching from `on`.
  def self.start!(name:, network:, by:, on:, notes: "")
    transaction do
      create!(name: name, network: network, notes: notes).tap { it.record_status!("researching", on: on, by: by) }
    end
  end

  def record_status!(status, on:, by:)
    history.create!(status: status, changed_on: on, recorder: by)
  end

  def status
    history.last&.status
  end

  def fault_count
    placements.count(&:fault?)
  end

  # Earnings summed per currency: amounts in different currencies are never added.
  def totals
    earnings.group_by(&:currency).sort.to_h.transform_values { |rows| rows.sum(&:amount) }
  end

  private

  def name_is_new
    taken = AffiliateProgram.where.not(id: id).exists?(["lower(name) = lower(?)", name])
    errors.add(:name, "is already a program here") if taken
  end
end
